# Error messages

This page lists the messages L4 gives when a file does not parse, does not type-check or stops while it runs, and the warnings it gives about code that probably does not do what you meant. Each entry quotes the message, says what causes it and how to fix it. Search the page for a phrase from your message.

- An **error** stops the file: it is not checked further, and its `#EVAL` lines do not run.
- A **warning** does not stop anything. The file still runs, but the code it points at is likely to be wrong.
- A parse error shows the line and the column where L4 stopped reading, then `unexpected ...` and a list of what it expected. The mistake is often just before that point.

Coming from another language? The [Cheat sheet](../cheat-sheet.md) shows the L4 spelling of familiar constructs. The tutorial [Fix errors](../../tutorials/getting-started/debugging-type-errors.md) walks through the errors beginners meet most.

## Entries

**Layout and syntax**

- [Incorrect indentation](#incorrect-indentation)
- [A HENCE or LEST that no rule can take](#a-hence-or-lest-that-no-rule-can-take)
- [IF without ELSE](#if-without-else)
- [Arguments on the lines below a function](#arguments-on-the-lines-below-a-function)
- [Calls in a row that read two ways](#calls-in-a-row-that-read-two-ways)
- [A call L4 cannot read](#a-call-l4-cannot-read)
- [Double equals sign](#double-equals-sign)
- [NOT followed by AND, OR, IMPLIES or UNLESS on one line](#not-followed-by-and-or-implies-or-unless-on-one-line)

**Types**

- [Pipes in sum types](#pipes-in-sum-types)
- [Bare positional payload in sum types](#bare-positional-payload-in-sum-types)
- [Branch type mismatch](#branch-type-mismatch)
- [Wrong number of arguments](#wrong-number-of-arguments)
- [Argument of the wrong type](#argument-of-the-wrong-type)
- [Two types with the same name](#two-types-with-the-same-name)
- [Several definitions with the same name](#several-definitions-with-the-same-name)

**Names and imports**

- [I could not find a definition for the identifier](#i-could-not-find-a-definition-for-the-identifier)
- [Module not found](#module-not-found)
- [A file passed over because of its capitals](#a-file-passed-over-because-of-its-capitals)
- [Import cycle](#import-cycle)
- [An imported module has errors](#import-module-has-errors)

**Definitions and clauses**

- [A clause written like a rule with a word between its inputs](#a-clause-written-like-a-rule-with-a-word-between-its-inputs)
- [Clauses with more or fewer patterns than the GIVEN names](#clauses-with-more-or-fewer-patterns-than-the-given-names)
- [Multi-clause DECIDE does not cover all cases](#multi-clause-decide-does-not-cover-all-cases)
- [Clause that is never used](#clause-that-is-never-used)
- [Annotation above a later clause](#annotation-above-a-later-clause)
- [A definition after clauses that is not another clause](#a-definition-after-clauses-that-is-not-another-clause)
- [Infinite loop detected](#infinite-loop-detected)

**Pattern matching**

- [Non-exhaustive pattern match](#non-exhaustive-pattern-match)
- [Redundant pattern match branch](#redundant-pattern-match-branch)
- [Non-exhaustive patterns at runtime](#non-exhaustive-patterns-at-runtime)

**Regulative rules**

- [#EVAL shows the rule instead of an outcome](#eval-shows-the-rule-instead-of-an-outcome)
- [A function named in an action](#a-function-named-in-an-action)
- [A name in an action refers to something in scope](#a-name-in-an-action-refers-to-something-in-scope)
- [EXACTLY is deprecated](#exactly-is-deprecated)

**Export**

- [An @export of clauses with no GIVEN](#an-export-of-clauses-with-no-given)
- [An @export with an input or result that cannot be sent yet](#an-export-with-an-input-or-result-that-cannot-be-sent-yet)
- [An @export with an input that has no written type](#an-export-with-an-input-that-has-no-written-type)
- [An @export that reaches an ASSUME it cannot be given](#an-export-that-reaches-an-assume-it-cannot-be-given)
- [An @export that reads an ASSUME with no written type](#an-export-that-reads-an-assume-with-no-written-type)

---

## Layout and syntax

L4 is layout-sensitive, like Python: indentation decides what belongs to what. Use spaces, not tabs, and indent a continuation line further than the line it continues.

<a id="parse-indentation"></a>

### Incorrect indentation

**Error:** `incorrect indentation (got 5, should be greater than 9)`

The line named is not indented far enough for the place it is in. Two common causes:

**The body of a definition starts left of the definition.**

```l4
GIVEN x IS A NUMBER
      y IS A NUMBER
GIVETH A NUMBER
        result x y MEANS
    x + y
```

Indent the body further than the line that defines the name:

```l4
GIVEN x IS A NUMBER
      y IS A NUMBER
GIVETH A NUMBER
result x y MEANS
    x + y
```

**A chain of `ELSE IF` lined up under the first `IF`.**

```l4
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
      c IS A BOOLEAN
GIVETH A NUMBER
result a b c MEANS
    IF a THEN 1
    ELSE IF b THEN 2
    ELSE IF c THEN 3
    ELSE 4
```

Each `IF` after an `ELSE` starts a new expression that must be indented further than the one before. Use `BRANCH` for a list of conditions instead:

```l4
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
      c IS A BOOLEAN
GIVETH A NUMBER
result a b c MEANS
    BRANCH
        IF a THEN 1
        IF b THEN 2
        IF c THEN 3
        OTHERWISE 4
```

BRANCH takes the first condition that is TRUE, and OTHERWISE covers the rest. See [BRANCH](../control-flow/BRANCH.md).

---

<a id="parse-second-lest"></a>

<a id="parse-second-hence"></a>

<a id="parse-hence-after-lest"></a>

<a id="parse-hence-or-lest-belongs-to-no-rule"></a>

### A HENCE or LEST that no rule can take

A `HENCE` or `LEST` belongs to the rule whose clauses it lines up with (see [Which rule a HENCE or LEST belongs to](../regulative/consequences.md#which-rule-a-hence-or-lest-belongs-to)). When that rule cannot take it, L4 names the rule and says where to write the keyword.

| The message says                    | What to do                                                   |
| ----------------------------------- | ------------------------------------------------------------ |
| `so it does not belong to any rule` | Move the keyword to the column the message gives.            |
| `already has a LEST` (or `HENCE`)   | A rule has one of each: move it to the rule it is meant for. |
| `It comes after that rule's LEST`   | Write `HENCE` before `LEST`.                                 |

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  deliver
  pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`sale` MEANS
  PARTY Seller
  MUST deliver
  WITHIN 3
  HENCE
    PARTY Buyer
    MUST pay 100
    WITHIN 7
LEST BREACH BY Seller
```

`This LEST is at column 1, so it does not belong to any rule. To make it the LEST of the rule that starts with PARTY at line 8, column 3, write it at column 3, in line with that rule's clauses.` Written as `  LEST BREACH BY Seller`, it is the Seller's.

- If the message also says to put what follows `HENCE` in brackets, do that too, or the rule written there takes the keyword.
- If the keyword's body is on the next line, move the body with it.
- After an operator such as `RAND`, or in `f WITH x IS …`, the same mistake shows as a plain `unexpected …` error at or near that word.

---

### IF without ELSE

**Error:** `unexpected ...` followed by `expecting %, ELSE, or space token` (at the end of a file, `unexpected end of input`)

```l4
GIVEN condition IS A BOOLEAN
GIVETH A NUMBER
result condition MEANS IF condition THEN 1
```

IF is an expression: it has to give a value whether the condition is TRUE or FALSE, so the ELSE is required.

**How to fix it:** Add the ELSE:

```l4
GIVEN condition IS A BOOLEAN
GIVETH A NUMBER
result condition MEANS IF condition THEN 1 ELSE 0
```

---

### Arguments on the lines below a function

**Error:** `unexpected 100` (the first argument), followed by a list of what was expected

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
      c IS A NUMBER
GIVETH A NUMBER
triple a b c MEANS a + b + c

r MEANS triple
    100
    200
    300
```

Arguments written on their own lines below a function name are not read as its arguments.

**How to fix it:** Write the arguments on the same line, or use `OF` with commas:

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
      c IS A NUMBER
GIVETH A NUMBER
triple a b c MEANS a + b + c

r MEANS triple OF 100, 200, 300
s MEANS triple 100 200 300
```

---

<a id="check-ambiguous-phrase"></a>

### Calls in a row that read two ways

**Error:** `This can be read in more than one way, such as`, followed by two readings

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
GIVETH A NUMBER
a `plus` b MEANS a + b

#EVAL 1 `plus` 2 `plus` 3
```

Two infix calls in a row can mean ``(1 `plus` 2) `plus` 3`` or ``1 `plus` (2 `plus` 3)``.

**How to fix it:** Add brackets around the call that comes first: ``#EVAL (1 `plus` 2) `plus` 3``.

---

<a id="check-unreadable-phrase"></a>

### A call L4 cannot read

**Error:** `I cannot read this as a call of`, followed by the function, with `_` for each input

```l4
GIVEN cond IS A BOOLEAN
      x IS A NUMBER
      y IS A NUMBER
GIVETH A NUMBER
`choose` cond `then` x `else` y MEANS IF cond THEN x ELSE y

#EVAL `choose` TRUE `else` 1 `then` 2
```

The words are in the wrong order, or an input is missing.

**How to fix it:** Write the words in the order of the definition, with every input: ``#EVAL `choose` TRUE `then` 2 `else` 1``.

- If the message adds that a name **hides** the function, a `GIVEN`, `LET` or `WHERE` nearby defines a name spelled like the function's first word. Rename that name.
- `Items written in a row are read as a call, but neither of the first two items here is a function` means two values stand side by side, such as `1 2`. Put an operator between them.

---

<a id="parse-unexpected-double-equals"></a>

### Double equals sign

**Error:** `unexpected ==`

```l4
GIVEN x IS A NUMBER
GIVETH A BOOLEAN
result x MEANS x == 5
```

L4 writes equality with a single `=`, or `EQUALS`. There is no assignment in L4, so `=` is never ambiguous.

**How to fix it:**

```l4
GIVEN x IS A NUMBER
GIVETH A BOOLEAN
result x MEANS x = 5
```

---

<a id="check-negation-reaches-over-connective"></a>

### NOT followed by AND, OR, IMPLIES or UNLESS on one line

**Error:**

```
On one line, NOT reaches to the end of the line, so this reads as

  NOT (`has a permit` AND `paid the fee`)

If that is the meaning, write those brackets in. If only

  `has a permit`

is negated, put the brackets around the NOT and that alone:

  (NOT `has a permit`) AND `paid the fee`

or move the AND to a line of its own, starting in the same
column as the NOT or further left.
```

```l4
GIVEN `has a permit` IS A BOOLEAN
      `paid the fee` IS A BOOLEAN
DECIDE `must apply` IF NOT `has a permit` AND `paid the fee`
```

`NOT` takes everything after it on its line, so this would mean "not (has a permit and paid the fee)", while most people read it as "has no permit, and paid the fee".
The two give different answers for anyone who did not pay the fee, so L4 asks which was meant instead of choosing.
Brackets around the first operand alone, ``NOT (`has a permit`) AND `paid the fee` ``, are refused too: the bracket closes around `has a permit`, not around the `NOT`.

So is `UNLESS`, which L4 reads as `AND NOT`: ``NOT `has a permit` UNLESS `paid the fee` `` on one line reads as ``NOT (`has a permit` AND NOT `paid the fee`)``.
So are the symbols that stand for the other connectives: `&&` and `...` for `AND`, `||` and `..` for `OR`, `=>` for `IMPLIES`.
The message names the connective you wrote, and when it is not `AND`, `OR` or `IMPLIES` it adds that the readings above write it as `AND NOT`, `AND`, `OR` or `IMPLIES`, which is how L4 reads it.

**How to fix it:** write the brackets for the reading you mean.

```l4
-- the whole of "has a permit and paid the fee" is negated
DECIDE `must apply` IF NOT (`has a permit` AND `paid the fee`)

-- only "has a permit" is negated
DECIDE `must apply` IF (NOT `has a permit`) AND `paid the fee`
```

Or move the connective you wrote (`AND`, `OR`, `IMPLIES`, `UNLESS`, `&&`, `||`, `=>`, `...` or `..`) to a line of its own: over several lines nothing is refused, and a connective that starts in the same column as the `NOT`, or further left, ends what the `NOT` negates.
See [NOT](../operators/logical.md#not).

---

## Types

### Pipes in sum types

**Error:** `expecting operator char`, pointing at the first `|`

```l4
DECLARE Colour IS ONE OF
    Red | Green | Blue
```

L4 does not separate the alternatives of a type with `|`.

**How to fix it:** Use commas, or one alternative per line:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

DECLARE Shape IS ONE OF
    Circle HAS radius IS A NUMBER
    Square HAS side IS A NUMBER
```

See [DECLARE](../types/DECLARE.md).

---

### Bare positional payload in sum types

**Error:** `unexpected NUMBER` followed by `expecting ,, ;, HAS, end of input, or space token`

```l4
DECLARE Shape IS ONE OF
    Circle NUMBER
```

An alternative that carries data names each field with `HAS`. L4 has no unnamed fields.

**How to fix it:** Name the field:

```l4
DECLARE Shape IS ONE OF
    Circle HAS radius IS A NUMBER
```

---

### Branch type mismatch

**Error:** `Both the THEN and the ELSE branch of an IF-THEN-ELSE and BRANCH-IF-THEN-OTHERWISE constructs must have the same type.`, followed by the type expected and the type found

```l4
GIVEN x IS A NUMBER
GIVETH A STRING
result x MEANS
    BRANCH
        IF x < 0 THEN "negative"
        IF x = 0 THEN 0
        OTHERWISE "positive"
```

Every branch of an IF, a BRANCH or a CONSIDER must give a value of the same type. Here two give a STRING and one a NUMBER.

**How to fix it:**

```l4
GIVEN x IS A NUMBER
GIVETH A STRING
result x MEANS
    BRANCH
        IF x < 0 THEN "negative"
        IF x = 0 THEN "zero"
        OTHERWISE "positive"
```

---

<a id="check-wrong-argument-count"></a>

### Wrong number of arguments

**Error:** `The function add (defined at ...) expects 2 arguments, but you are applying it to 3 arguments here.`

A call gives a function more or fewer arguments than its `GIVEN` names.

**How to fix it:** Check the function's `GIVEN` and give one argument for each input, in the same order:

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
GIVETH A NUMBER
add a b MEANS a + b

#EVAL add 1 2
```

---

<a id="check-type-mismatch"></a>

### Argument of the wrong type

**Error:** `The first argument of function append (defined at ...) is expected to be of type LIST OF a but is here of type STRING`

A function was given a value of a type it does not take. A common case is mixing up two prelude functions with similar names:

| Function | Written            | Works on | Example                          |
| -------- | ------------------ | -------- | -------------------------------- |
| `APPEND` | between its inputs | STRING   | `"hello" APPEND " world"`        |
| `append` | before its inputs  | LIST     | `append (LIST 1, 2) (LIST 3, 4)` |

**How to fix it:** Use the function for the type you have. `CONCAT` also joins strings, and needs no import:

```l4
IMPORT prelude

DECIDE greeting IS "hello" APPEND " world"
DECIDE numbers IS append (LIST 1, 2) (LIST 3, 4)
DECIDE `the same greeting` IS CONCAT "hello", " world"
```

---

### Two types with the same name

**Error:** a type mismatch whose two types are spelled the same, each followed by where it was declared, such as `Verdict (Verdict defined at verdicts.l4:1:9-16)` against `Verdict (Verdict defined at verdicts.l4:3:9-16)`

```l4
DECLARE Verdict IS ONE OF yes, no

DECLARE Verdict IS ONE OF maybe, perhaps

GIVEN x IS A BOOLEAN
`pick` MEANS IF x THEN yes ELSE maybe
```

The file declares two different types called `Verdict`, and `yes` belongs to the first and `maybe` to the second.
So the two branches of the `IF` have different types, though both are called `Verdict`.
When the two types of a mismatch are spelled the same, L4 adds where each was declared, so that you can tell them apart.
The numbers after the file name are the line, then the columns.

Writing the name of such a type, in a `GIVETH` for example, gives a different message: [several definitions with the same name](#several-definitions-with-the-same-name), because L4 cannot tell which of the two you mean.

**How to fix it:** Declare each name once.
Rename one of the two types, or delete the `DECLARE` that repeats the other.

---

<a id="check-ambiguous-identifier"></a>

<a id="check-ambiguous-type"></a>

### Several definitions with the same name

**Error:** `There are multiple definitions for the identifier Date and I do not have sufficient information to make a choice between them.`, followed by the candidates and their types

Some names have several definitions told apart by their types, such as `Date` and `Time` in the date and time libraries. When L4 cannot tell from the context which one is meant, it asks. This often happens when such a call is followed by a word written between two inputs, as in ``Date 10 1 2024 `is before` Date 11 1 2024``.

**How to fix it:** Put each call in parentheses, or say the expected type with `GIVETH`:

```l4
IMPORT daydate

#EVAL (Date 10 1 2024) `is before` (Date 11 1 2024)
```

A type you declare yourself is ambiguous in the same way when it has the same name and the same number of parameters as a built-in type.
`DECLARE EVENT party action HAS ...` clashes with the built-in `EVENT`, and `DECLARE MAYBE a HAS ...` with the built-in `MAYBE`.
L4 then reports this error at each place that names the type, with your type and the built-in one as the two options, and nothing else about the use.
Give your type another name.
A type called `EVENT` with no parameters is not affected, because the built-in `EVENT` takes two.

---

## Names and imports

<a id="check-unknown-identifier"></a>

### I could not find a definition for the identifier

**Error:** `I could not find a definition for the identifier`, then the name, then `which I have inferred to be of type:` and the type L4 expected it to have

L4 met a name that nothing in scope defines. The usual causes:

- **A library is not imported.** `map`, `filter`, `all`, `any`, `sum`, `fromMaybe` and `APPEND` come from the prelude, which is never loaded automatically. Add `IMPORT prelude`. The same goes for `Date` (`IMPORT daydate`) and the other [standard libraries](../libraries/README.md).
- **A typo or a different spelling**, in a function name or a field name: `person's fullname` where the record declares `full name`. The type L4 shows helps: for a field it is `FUNCTION FROM Person TO ...`.
- **The wrong case.** Keywords and built-in values are upper case: `TRUE` and `FALSE`, not `True` or `true`; `NOTHING`, `JUST`, `LEFT`, `RIGHT`.
- **An `IMPORT` below a section heading.** `IMPORT` lines count only before the first `§`; one placed after it is ignored, so the names it should bring in are not defined. Move it to the top of the file.
- **A name defined somewhere it cannot be seen.** A name defined in the `WHERE` or `LET` of one definition exists only inside that definition.
- **A type that was never declared**, such as `Money` in `GIVEN amount IS A Money`. L4 reports the type at every place it is written, each at its own position, and nothing else about it: a `Money` in two `GIVEN`s and a `GIVETH` is three errors, and the rule that uses a `Money` is not also reported as having the wrong type.

**How to fix it:** Correct the spelling, or add the `IMPORT`:

```l4
IMPORT prelude

DECIDE total IS sum (LIST 1, 2, 3)
DECIDE `is ready` IS TRUE
```

---

<a id="import-module-not-found"></a>

### Module not found

**Error:** `I could not find a module with this name: helpers`, then `I have tried the following locations:` and the places that were tried. The list ends with the standard library built into `l4`, for example `the stdlib embedded in this binary (20 modules, not among them)`, or `the stdlib embedded in this binary (skipped: JL4_LIBRARY_PATH is set)` when that variable is set. On the command line, `l4` also prints `Warning | [Import Resolution] Module not found: helpers`.

An `IMPORT` names a module that is neither a standard library nor a file `helpers.l4` in your project's root folder or beside the importing file.
This stops `l4 check`, `l4 run` and deploying, even if nothing from the module is used.

Capital letters count in a module name, so `IMPORT dayDate` does not find `daydate.l4`, on any computer.
When the name you wrote differs only in its capitals from a module L4 can see, the error has one more line, second, which names the spelling to use:

```
I could not find a module with this name: dayDate
Capital letters count in a module name: `dayDate` and `daydate` are different names. Did you mean `daydate`?
I have tried the following locations:
...
```

When several modules differ from your spelling only in capitals, the line lists them all: ``Did you mean one of: `DayDate`, `daydate`?``.
When a name differs by more than capitals, in a way some disks ignore, such as `ß` for `ss`, the line begins `Module names must match exactly, letter for letter:` instead.
The line never suggests the file you are in, and never a file whose name ends in `.L4` rather than `.l4`: no `IMPORT` can reach such a file until it is renamed, so it gets a line of its own.
When the only near match is the file you are in, as for `IMPORT foo` written in `Foo.l4`, the line says so instead: `` `foo` differs from `Foo`, the name of this file's own module, only in its capitals. If you meant this file, remove the IMPORT: a module cannot import itself, and a file's own definitions need no IMPORT. ``

When a file of the module's name is there but its name ends in `.L4` rather than `.l4`, as for `rates.L4` beside `IMPORT rates`, the error names that file and says to rename it, on a line after the one above when both apply:

```
I could not find a module with this name: rates
`IMPORT rates` cannot use `rates.L4`, because a module's file name must end in `.l4`, in small letters. To use that file, rename it to `rates.l4`.
I have tried the following locations:
...
```

When the capitals of the file's name are wrong as well, as for `Rates.L4`, the reason is ``a module's file must be named exactly `rates.l4`, and capitals count``.
When the name differs in more than capitals, as for `strasse.L4` and `` IMPORT `straße` ``, the reason ends `letter for letter` instead.
When several files qualify, the line names them all.
The line never names the file you are in.

**How to fix it:**

- Check the name. A name with a hyphen needs backticks: ``IMPORT `legal-persons` ``. `IMPORT` takes a module name, not a path: a folder in front of the name is ignored.
- Check the capitals, and write the name exactly as the file spells it: `IMPORT daydate` for `daydate.l4`.
- If a file of the module's name ends in `.L4` rather than `.l4`, rename it to `daydate.l4`: no spelling of the `IMPORT` reaches it.
- Put your own module in the project's root folder or beside the file that imports it.
- If `JL4_LIBRARY_PATH` is set, the built-in standard library is not used at all, so that folder must hold every library you import, `prelude.l4` included.

[IMPORT](../libraries/README.md#import) describes module names and where they are found; [How IMPORT finds libraries](../libraries/resolution.md) gives the full search order for operators and library developers.

---

<a id="import-case-variant-skipped"></a>

### A file passed over because of its capitals

**Warning:**

```
`IMPORT math` did not use `Math.l4` beside the importing file, because capital letters count in a module name: `Math` and `math` are different names.
It used the standard library's `math` instead.
To use that file, change the IMPORT to `Math`, or rename the file to `math.l4`.
```

An `IMPORT` found a module, but a folder that L4 searches before the place it found it holds a file of that name in other capitals.
Capital letters count in a module name, so L4 did not use that file.
Here the `IMPORT` says `math`, the file beside it is `Math.l4`, and L4 used the standard library's `math`; a name that only `Math.l4` defines is then reported as undefined.
This is a warning: the file is still checked and run, with the module the `IMPORT` found.

When the file passed over is the file the `IMPORT` is in, as for `Math.l4` that writes `IMPORT math`, the warning says so, and offers no fix that would make the file import itself.

**How to fix it:**

- To use your file, write the `IMPORT` with the file's exact capitals, `IMPORT Math`, or rename the file to match the `IMPORT`.
- If you meant the module L4 used, nothing needs to change, but the warning stays until your file has a name that is not that module's in any capitals.

[Reading the resolver's output](../libraries/resolution.md#reading-the-resolvers-output) gives every wording of this warning and when it appears.

---

<a id="import-cycle"></a>

<a id="import-self-import"></a>

### Import cycle

**Error:** `This IMPORT makes a ring of imports: a.l4 -> b.l4 -> a.l4.` or `A file cannot import itself.`

Files import each other in a ring, directly or through other files. L4 checks the files a file imports before the file itself, so a ring can never be checked. The error is on the `IMPORT` that closes the ring. Files that import a file in the ring get an error on that `IMPORT` too.
Nothing in a file on the ring, or in a file that imports one, is evaluated, as for [an imported module with errors](#import-module-has-errors).

**How to fix it:** move what both files need into a new file that both import, or remove an `IMPORT` the file doesn't use.

---

<a id="import-module-has-errors"></a>

### An imported module has errors

**Error:** `The imported module lib has errors (line 3: The second argument of PLUS is expected to be of type)`, or `The imported module mid imports a module with errors.`, or `The imported module lib could not be checked; see the errors in it.`

The error is on an `IMPORT` line, and it points at an error in the module that line imports, or in one that module imports.
That error is reported in the module that has it too, on its own line, and that is where you fix it.

- The first form quotes the first line of the module's first error, and says which line of the module it is on.
  When there is no line to quote, it stops at `The imported module lib has errors`.
- The second form means that the module you import is fine itself, but a module it imports, directly or not, has errors, or does not exist.
  Follow the `IMPORT` lines down until you reach the module with the error.
  When that error is an `IMPORT` that finds no module, [nothing is stopped](#import-missing-below).
- The third form means that the module could not be read as L4 at all, usually because it does not parse.

**While this error is on an `IMPORT` in a file, nothing in the file is evaluated, with one exception.**
Its `#EVAL`, `#ASSERT` and `#TRACE` lines do not run, even a line that uses nothing from the broken module, such as `#EVAL 1 PLUS 1`.
The same holds for every file that imports this one, directly or not, since its `IMPORT` gets the second form of the error.
The exception is a second form that comes only from an `IMPORT` that finds no module, which stops nothing ([below](#import-missing-below)).

- `l4 run` prints the errors and no results, and exits with status 1.
  `l4 check` fails.
- `l4 trace` says that evaluation failed.
  `l4 prove`, `l4 coverage` and `l4 batch` refuse the file, as they refuse a file that does not type-check, and print the errors.
- The editor shows the errors and no results for the file.
  A decision graph of a rule in the file can still be drawn.
  Where the rule calls another rule, answering the graph's questions makes it say that evaluation failed: `A module this file imports has errors, so nothing is evaluated; the error on its IMPORT names it.`
  The **Interview** tab asks no question about a rule in the file, and gives the same sentence instead.
- The REPL names the module when it loads the file, and again for each line you ask it to evaluate: ``This file imports `lib`, which has errors, so nothing is evaluated; `l4 check` on the file shows the errors.``
  The REPL does not see a change to a file it has already checked, even on `:reload` or `:reset`, so once the module is fixed, start the REPL again; the message says so too.
- A module that `:import` added in the REPL stops every line in the same way, and the REPL says so: `` `:import` added `lib`, which has errors, so nothing is evaluated; `:imports` lists what `:import` added, and `:reset` removes it. ``

What this does not cover:

- <a id="import-missing-below"></a>An `IMPORT` that finds no module gets a different error, [Module not found](#import-module-not-found), and it does not stop evaluation.
  The rest of that file is still evaluated.
  So is a file that imports such a file, directly or not: its `IMPORT` still gets the second form of the error above, so `l4 run` exits with status 1, but its `#EVAL` and `#ASSERT` lines run.
  What stops evaluation is an error in a module (a type error, or a file that does not parse) or a ring of imports, in the file or in a module it imports.
- A bundle sent as a zip of files straight to the `/deployments` endpoint of jl4-service is still evaluated in one case.
  This holds for a service you run yourself and for Legalese Cloud, which accepts such a zip from a signed-in caller and passes it to the service as it is.
  When the only errors in a module its file imports are names that module reads and never declares, which the deploy tolerates, the service accepts the bundle and evaluates its functions.
  A function that reads nothing from that module answers as usual.
  A function that reads a name from it gets an error that names the module and what is wrong with it: `` `the answer` is defined in lib.l4, which is not evaluated, because it reads `flag` and never declares it. Declare it in lib.l4 and deploy again. ``
  `l4 deploy` and `l4 redeploy` refuse such a file before they upload anything, as [Using the l4 CLI](../../tutorials/getting-started/l4-cli.md#deploy-update-list-remove) says of `l4 deploy`, and the editor's **Deploy** stays off for it, as [Deploy your rules](../../tutorials/deploying-rules/exporting-rules-for-deployment.md#step-3-deploy) says.

**How to fix it:** fix the error in the imported module.
The file's `#EVAL` lines run again once every module it imports, directly or not, checks.

---

## Definitions and clauses

### A clause written like a rule with a word between its inputs

**Error:**

```
This clause is written the way a rule with a word between its inputs is written, like this one:

  c `costs` n

A rule written that way is one definition, so it cannot be split into clauses.
Write it once and tell the cases apart inside it with CONSIDER, or write the clauses with a name of their own first, one pattern for each input, as in DECIDE price Red 0 IS ...
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      n IS A NUMBER
GIVETH A NUMBER
c `costs` n MEANS n
Red `costs` 0 MEANS 1
```

**What went wrong:** A rule can be written with a word between its inputs, so that a call reads like a sentence: ``c `costs` n`` defines a rule, and ``Red `costs` 0`` calls it. This is called a **"mixfix"** rule. It is one definition, and L4 finds it by its word wherever it is called.
It has no clauses.
The last line looks like one more case of it, "when the colour is Red and the number is 0, the answer is 1", but it is not one.
A list of clauses is a different way of writing a rule: the rule's name comes first, then one pattern for each input (`DECIDE price Red 0 IS 1`).
A line with the word in the middle is the first kind, so L4 refuses it, once, at its first word, rather than read it as a clause of a rule named `Red`.

The same error appears when every line of the rule is written that way, with no one-definition form to compare with:

```l4
c `costs` 0 MEANS 0
c `costs` n MEANS n
```

There L4 recognises the form from the first word of the line being one of the `GIVEN` inputs (`c`), followed by a word that is none (`costs`).
That is how a rule with a word between its inputs begins. A clause begins with the rule's name instead, and a rule cannot be named like one of its own inputs.
This message begins "This clause begins with c, an input of the GIVEN, and then the word `costs`."

A line in the same form with a bare name for every input, and no literal, is not read as a clause, because nothing in it tells cases apart; it is read as a definition:

```l4
c `costs` n MEANS n
Red `costs` n MEANS 1
```

and is refused too, for the same reason. Its message begins "This definition is written the way the rule", shows the rule, and says which name in the line (`Red`) the `GIVEN` does not name.

**How to fix it:** Two ways, whichever reads better.

Write the rule once, and tell its cases apart inside it with `CONSIDER`:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      n IS A NUMBER
GIVETH A NUMBER
c `costs` n MEANS
  CONSIDER c
  WHEN Red THEN IF n EQUALS 0 THEN 1 ELSE n
  OTHERWISE n

#EVAL Red `costs` 0
```

or write the cases as clauses with a name of their own in front, one pattern for each input, in the order of the `GIVEN`:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      n IS A NUMBER
GIVETH A NUMBER
DECIDE price Red 0 IS 1
DECIDE price c n IS n

#EVAL price Red 0
```

The second way is called as `price Red 0`, not as ``Red `costs` 0``. Do not reuse the word of a rule that is written with a word between its inputs as the name of the clauses: in a file with both ``c `costs` n`` and a rule of clauses named `costs`, the call `costs Red 0` finds the one-definition rule.

**What this does not catch:** The check has to be able to see the rule. It sees a rule written with a word between its inputs when the file, or a file it imports, defines it in one piece; and it sees a line that begins with one of the `GIVEN` inputs followed by a word that is none.
Two shapes are not recognised.
A rule whose every line begins with a constructor, ``Red `costs` 0`` and ``Green `costs` n`` with no ``c `costs` n`` anywhere, is accepted as clauses of rules named `Red` and `Green`, and a call written ``Red `costs` 0`` does not find them.
A rule whose words come first, `` `tax on` x `item costing` y ``, written as clauses is still refused as having more patterns than the `GIVEN` names inputs ([Clauses with more or fewer patterns than the GIVEN names](#clauses-with-more-or-fewer-patterns-than-the-given-names)), in several messages.

**What is not refused:** a line whose `GIVEN` names an input where the rule has its word is an ordinary rule, however much it looks like the mixfix one.
Beside ``a `plus` b``, a rule `total plus y` with the `GIVEN` `plus` and `y` is a rule called `total` that takes two inputs, and so is ``decision `is eligible` `` when `` `is eligible` `` is one of its `GIVEN` inputs; the same goes for the clauses `DECIDE fee costs 0 IS 0` and `DECIDE fee costs n IS n` when the `GIVEN` names `costs`.
The definition lines are left alone, and the rules they define are called as usual, `total 3 4`.
Inside such a rule, the inputs mean themselves: the body `total plus y` uses the inputs `plus` and `y` ([Mixfix functions](../functions/README.md#mixfix-functions)).

---

<a id="check-clause-pattern-count"></a>

### Clauses with more or fewer patterns than the GIVEN names

**Error:**

```
Each clause of `g` has 2 patterns, but its GIVEN names 1 input.
A clause needs one pattern for each input the GIVEN names, in the same order.
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
GIVETH A NUMBER
DECIDE g Red   Red IS 1
DECIDE g Green c   IS 2
```

**What went wrong:** A rule written as a list of clauses takes its inputs from the `GIVEN` above the clauses, in order.
The first pattern in each clause is matched against the first input the `GIVEN` names, the second pattern against the second input, and so on.
Here each clause has two patterns, but the `GIVEN` names only one input, `c`, so L4 cannot tell which input each pattern is about.
The error appears once, at the first clause.
A clause body may still read an input the `GIVEN` names; L4 checks it against the type the `GIVEN` declares, so only a body that uses it as something else draws a second error.
L4 says nothing about missing or unused clauses until the counts agree.

A `GIVEN` that declares only a type, such as `GIVEN a IS A TYPE`, names no inputs, so clauses with patterns under it draw the same error, ending "its GIVEN names no inputs".

**How to fix it:** Name one input in the `GIVEN` for each pattern, in the order the patterns appear:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      d IS A Colour
GIVETH A NUMBER
DECIDE g Red   Red IS 1
DECIDE g Green d   IS 2
```

or give every clause one pattern for each input the `GIVEN` names.

A list of clauses with no `GIVEN` at all is allowed.
L4 then works out the type of each input from the patterns and the clause bodies, and where it has to name an input, as `l4 render` does, it calls them `input 1`, `input 2`, and so on.
Such clauses cannot be published with `@export`, even a single one; see [An @export of clauses with no GIVEN](#an-export-of-clauses-with-no-given).

---

<a id="lint-non-exhaustive-clauses"></a>

### Multi-clause DECIDE does not cover all cases

**Warning:**

```
This multi-clause definition does not cover all cases. The following clauses are still needed:

  DECIDE `price` Blue IS
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
GIVETH A NUMBER
DECIDE price Red   IS 1
DECIDE price Green IS 2
```

**What went wrong:** The clauses of `price` match `Red` and `Green` but no clause matches `Blue`, so `price Blue` would stop evaluation with an error. This is a **compile-time warning** (not an error); an editor underlines it from the first clause's name to the last's.

**How to fix it:** Add each listed clause and write its result after `IS`:

```l4
DECIDE price Blue IS 3
```

Or end the group with a clause that matches anything, written with the `GIVEN` name:

```l4
DECIDE price c IS 0
```

When the rule has only one clause, the first line reads "This clause does not cover all cases." instead.

**Note:** Rules whose clauses match enumeration values or `TRUE`/`FALSE` are checked, and so are rules whose clauses match particular numbers or texts.
A number or a piece of text is one value of its input, and there is no end of the others, so such a rule is complete only with a clause written with the input's name, and the warning suggests that clause: ``DECIDE `describe` n IS`` for `DECIDE describe 0 IS "zero"` and `DECIDE describe 1 IS "one"`.
The other inputs of the same rule are still analysed, the gaps under each number first and then the clause for every other number.
Rules that match lists or `MAYBE` values, or an enumeration declared in another file, get no warning where the check would have to tell such values apart, not even for a number nested inside one; where the other inputs settle the question first it still warns, and when every clause of such a rule has a number or a piece of text in it, the warning suggests the one clause with every input's name and nothing finer.
`EXACTLY` of a number, a piece of text or a value of an enumeration is read as that value, and `EXACTLY` of the input's own name matches every input; any other `EXACTLY` counts for nothing on a number, text or date input, and in such a field of a record, stops the check on an enumeration input, and stops it on any input when its expression mentions the input itself.
An input or a field declared under another name for a number (`DECLARE Age IS A NUMBER`) is a number to the check.
When a clause counts for nothing that way, the warning lists only what the clauses without a number or a piece of text leave open, since a keyed gap could be one that clause covers.
A suggested number prints as the clauses spelled it, and a suggested piece of text as L4 writes it, with `"` and `\` escaped.
A rule whose clauses match enumeration values only gets no warning when it would need more than 64 clauses listed, or more than 10000 steps to find them; when its clauses match numbers or texts, the warning lists instead only the clauses that the clauses without a number or a piece of text leave open, which, when every clause names a number or a text, is the clause with every input's name alone.
[Several clauses](../functions/DECIDE.md#several-clauses), under DECIDE, gives an example of each.
A rule of one clause that is not checked keeps whatever warning a CONSIDER would give (see [Non-exhaustive pattern match](#non-exhaustive-pattern-match)), listing WHEN branches, now at the clause; a CONSIDER reads numbers, texts and `EXACTLY` the same way, so a missing case over them is reported in either spelling; the two can differ for a repeated value, and where a branch or clause names a constructor of a `MAYBE`, an `EITHER`, a list or a type from another file (see [CONSIDER](../control-flow/CONSIDER.md)).
See [Several clauses](../functions/DECIDE.md#several-clauses).

---

<a id="lint-unreachable-clause"></a>

### Clause that is never used

**Warning:**

```
This clause of `describe` is never used, and neither is the clause after it.
The clause above it matches every input, so `describe` never gets this far.
Move these clauses above that one, or remove them.
```

**What you wrote:**

```l4
DECLARE Status IS ONE OF Active, Suspended, Closed

GIVEN status IS A Status
GIVETH A STRING
DECIDE describe status IS "some status"
DECIDE describe Active IS "running"
DECIDE describe Closed IS "stopped"
```

**What went wrong:** A rule written as a list of clauses tries them from the top, and the first clause that matches is the one that applies. The first clause here matches every status, because its pattern is `status`, the name of the input itself. So `describe Active` is `"some status"`, and the two clauses below it are never reached. The warning appears once, at the first clause that cannot be reached, and says how many more follow it.

A clause that is never used is still checked against the rule's `GIVEN` and `GIVETH`, so a mistake inside it, such as a misspelt name or an answer of the wrong type, is still reported.

Only the clauses after one that matches every input are warned about: a clause whose every pattern is its input's own name, `_`, or a new name.
A pattern that is not a value of its input's type is a new name, such as `other`, or `Gren` where `Green` was meant, and a new name matches anything.
The warning then names it:

```
This clause of `colour` is never used, because the clause above it with the new name `Gren` matches every input.
`Gren` is not a value of its input's type, so it is a new name, and a new name matches anything.
If you meant a value, correct the spelling; if you meant to match anything, move that clause below the others.
```

This holds in rules that match numbers or text too.
It is not given when a pattern of the rule does not fit its input's type, since the rule is then an error.
A new name inside a larger pattern draws no warning: after `(JUST Gren)`, a clause for `(JUST Blue)` is never used, and nothing says so.
There is no warning for a clause that repeats one above it.

**How to fix it:** Put the clauses for particular cases first and the clause that matches anything last, or remove the clause that can never be reached.

---

<a id="lint-misplaced-clause-annotation"></a>

### Annotation above a later clause

**Warning:**

```
This @export is above the second clause of `colour code`, where it is not used.
A rule written as clauses takes its @export from above its GIVEN only.
Move it there, or remove it.
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green

GIVEN c IS A Colour
GIVETH A NUMBER
DECIDE `colour code` Red IS 1
@export the green code
DECIDE `colour code` Green IS 2
```

**What went wrong:** A rule written as clauses is one rule, and its annotations are written once, where a rule written as one definition has them.
An `@export` between two clauses does not publish the rule, a `@desc` there does not describe it, and an `@nlg` there is not used when the rule is put into words.
The warning appears once at each such annotation.

Definitions that share a name but are told apart by their types, such as `DECIDE show n IS n + 1` followed by `DECIDE show b IS b AND TRUE`, are separate definitions rather than one rule, and each keeps the annotations above it, so they draw no warning.

**How to fix it:** Move the annotation to where the rule's own annotations go, or remove it.
An `@desc` or `@export` goes above the rule's `GIVEN`, or above its first clause if it has no `GIVEN`.
An `@nlg` goes on the line above the first clause.

---

<a id="lint-clause-arity-changed"></a>

### A definition after clauses that is not another clause

**Warning:**

```
This definition of `f` is not another clause of the clauses above it.
Each of those has 1 pattern, and this one has 2 inputs, `Red` and `Blue`, so it is a separate rule, and what follows its name is the names it gives its inputs, not patterns.
If it is meant as another clause, give it as many patterns as the others have; if it is a rule of its own, give it a GIVEN of its own.
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
GIVETH A NUMBER
DECIDE f Red IS 1
DECIDE f c IS 2
DECIDE f Red Blue IS 3
```

**What went wrong:** Clauses that follow one another are gathered into one rule when they have the same name and the same number of patterns after it.
The first two clauses have one pattern each, so they are one rule.
The third has two, so it is not a clause of that rule: it is a rule of its own that takes two inputs and calls them `Red` and `Blue`, whatever else those words mean elsewhere.
It checks, and `f Green Red` gives 3, where a reader of the three lines might have expected L4 to be looking for the colour Red and the colour Blue.
The warning appears once, at the name in the definition, and only for a definition that has no `GIVEN` of its own and follows a rule written as clauses directly.

**How to fix it:** If the line was meant as another clause of the rule above, give it as many patterns as the clauses above have (here, one).
If it is a rule of its own, say so with a `GIVEN` of its own, which also gives its inputs their types:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      d IS A Colour
GIVETH A NUMBER
f c d MEANS 3
```

---

<a id="eval-infinite-loop"></a>

### Infinite loop detected

**Error:** `Infinite loop detected while trying to evaluate: x PLUS 1`

```l4
x MEANS x + 1
#EVAL x
```

To find `x`, L4 needs `x + 1`, which needs `x` again. L4 notices this for a value defined in terms of itself and stops with this error.

A function that calls itself with new inputs, and never reaches a case that stops, is not caught as a loop.
If each call waits for the next one's answer, as in `1 + f (n + 1)`, L4 stops a million calls deep with `Stack overflow: Recursion depth of 1000000 exceeded.` (set `JL4_MAX_FRAME_DEPTH` to change the limit).
If the call is the last thing the function does, as in `f n MEANS f (n + 1)`, its `#EVAL` never answers.
A contract can reach the same limit although it ends: where a rule that names itself, or rules that name each other, through `LEST` are joined by a `RAND` or an `ROR`, an event very many windows past a deadline can be slow to evaluate and, near a million windows, can stop with this error, so choose a unit of time that keeps the count in thousands (see [Deadlines and consequences](../regulative/consequences.md)).

**How to fix it:** If you meant recursion, give it a case that stops:

```l4
GIVEN n IS A NUMBER
GIVETH A NUMBER
factorial n MEANS
    IF n <= 1 THEN 1
    ELSE n * factorial (n - 1)

#EVAL factorial 5
```

If you did not, you probably meant another name on the right-hand side.

---

## Pattern matching

<a id="lint-non-exhaustive-match"></a>

### Non-exhaustive pattern match

**Warning:**

```
The following branches still need to be considered:

  WHEN Suspended THEN
```

```l4
DECLARE Status IS ONE OF Active, Suspended, Closed

GIVEN status IS A Status
GIVETH A STRING
describe status MEANS
    CONSIDER status
    WHEN Active THEN "running"
    WHEN Closed THEN "stopped"
```

The branches of the CONSIDER do not cover every value of its type. The file still runs, but evaluating the CONSIDER on a value with no branch stops with an error (see [Non-exhaustive patterns at runtime](#non-exhaustive-patterns-at-runtime)).

**How to fix it:** Add the branches the warning lists, or an OTHERWISE for everything else:

```l4
DECLARE Status IS ONE OF Active, Suspended, Closed

GIVEN status IS A Status
GIVETH A STRING
describe status MEANS
    CONSIDER status
    WHEN Active THEN "running"
    WHEN Closed THEN "stopped"
    OTHERWISE "unknown"
```

What the check covers:

- Enumerations declared in the same file, records and BOOLEAN are checked, including inside `WHERE` and `LET` definitions.
- A NUMBER, a STRING or a DATE has no end of values, so a CONSIDER over one is complete only with an OTHERWISE, and the warning suggests it. A WHEN with a number or a piece of text, and an `EXACTLY` of one or of a value of an enumeration, matches that value, as in a [rule written as clauses](#multi-clause-decide-does-not-cover-all-cases).
- The contents of MAYBE, EITHER and LIST values are checked: `WHEN JUST Red` over a `MAYBE Colour` asks for `WHEN JUST Green` and `WHEN JUST Blue`. A missing `NOTHING` or `EMPTY` branch is not reported, so a CONSIDER with only `WHEN JUST x` gets no warning.
- A CONSIDER over an enumeration declared in an imported file gives no missing-case warning at all.

[CONSIDER](../control-flow/CONSIDER.md#missing-and-redundant-branches) gives the full rules, and [Exhaustiveness](../../concepts/type-system/exhaustiveness.md) explains why the check works this way.

---

<a id="lint-redundant-branch"></a>

### Redundant pattern match branch

**Warning:** `The following CONSIDER branch is redundant:`, followed by the branch

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
GIVETH A STRING
label c MEANS
    CONSIDER c
    WHEN Red THEN "r"
    OTHERWISE "x"
    WHEN Blue THEN "b"
```

A branch can never be reached, because the branches above it, here the OTHERWISE, already cover every value it could match. A number repeated in another spelling (`WHEN 1.0` after `WHEN 1`) is also redundant.

**How to fix it:** Delete the branch, or move it above the more general one.

---

<a id="eval-non-exhaustive-patterns"></a>

### Non-exhaustive patterns at runtime

**Error:**

```
The value
  Withdrawn
reached a CONSIDER that has no branch for it.
Add a WHEN branch for this case, or a catch-all OTHERWISE branch.
The typechecker's exhaustiveness warning lists all missing branches.
```

**What went wrong:** Evaluation reached a CONSIDER whose branches do not cover the actual value of the scrutinee (shown in the message). Either the [warning](#non-exhaustive-pattern-match) was ignored, or the check could not see the gap: a missing `NOTHING` or `EMPTY` branch, or a missing value of an enumeration declared in another file, gets no warning. A directive that stops this way makes `l4 run` exit with an error.

**How to fix it:** Add branches for the missing cases, or an OTHERWISE branch for everything else. A CONSIDER over a NUMBER, a STRING or a DATE always needs an OTHERWISE.

When the rule was written as a list of clauses rather than with a CONSIDER, the message talks about its clauses instead:

```
No clause of `label` matches these inputs.
The value that the last clause could not match is
  Suspended
Add a clause for this case, or end the clauses with one that matches every input.
```

Here `label` has a clause for `Active` and one for `Closed`, and was asked about `Suspended`. Add a clause for the missing case (the warning [Multi-clause DECIDE does not cover all cases](#multi-clause-decide-does-not-cover-all-cases) lists the clauses still needed), or end the list with a clause whose pattern matches anything. A rule with only one clause says "The only clause of `label` does not match these inputs." instead.

---

## Regulative rules

### #EVAL shows the rule instead of an outcome

**Symptom:** `#EVAL` of a regulative rule prints the rule back (`PARTY Seller MUST ...`) instead of saying whether it was complied with.

A regulative rule is a `DEONTIC` value: it says what is owed, not what happened. To see an outcome, run it against events with `#TRACE`, giving a start time and what each party did and when:

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF `deliver the goods`, `pay`

GIVETH A DEONTIC Party Action
`the delivery duty` MEANS
    PARTY Seller
    MUST `deliver the goods`
    WITHIN 14
    HENCE FULFILLED
    LEST BREACH

#TRACE `the delivery duty` AT 0 WITH
    PARTY Seller DOES `deliver the goods` AT 3
```

This gives `FULFILLED`. See [Regulative rules](../regulative/README.md) and [EVENT](../regulative/EVENT.md).

---

<a id="check-action-pattern-not-comparable"></a>

### A function named in an action

**Error:**

```text
This pins a value that cannot be compared.

  `rent with service charge` (defined at rent.l4:5:1-27)

is of type

  FUNCTION FROM NUMBER TO NUMBER

An action written with a value in it accepts only events carrying that
same value, which means comparing the two. Two functions cannot be
compared, so no event could ever match this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

**What you wrote**, in a file called `rent.l4`:

```l4
DECLARE Party IS ONE OF Tenant
DECLARE Action IS ONE OF `pay rent` HAS amount IS A NUMBER

GIVEN a IS A NUMBER
`rent with service charge` a MEANS a PLUS 10

GIVETH A DEONTIC Party Action
`lease` MEANS
  PARTY Tenant
  MUST `pay rent` `rent with service charge`
  WITHIN 10
```

**What went wrong:** A name written as an argument of an action refers to what it names when it names something in scope (see [A name in an action](../regulative/consequences.md#a-name-in-an-action)).
Here that is a function: it counts whether its type is written as a function type, is a name for one (`DECLARE Pricer IS A FUNCTION FROM NUMBER TO NUMBER`), or comes from a lambda defined above the rule.
An event matches the action only when its argument equals what the name refers to, and two functions cannot be compared, so no event could match.
This error is the only one given for the mistake: the action expects a `NUMBER` there, but that is not reported as a second error.

**How to fix it:** To compare with what the function gives, apply it in brackets: ``MUST `pay rent` (`rent with service charge` 100)``.
If a name that matches any amount was meant, give it a name that nothing else in scope uses.

**A value that holds a function.** A value that holds a function cannot be compared either: a `LIST OF` functions, or a `MAYBE` of one, since comparing two lists compares their elements.
The error is given once, and says that the type holds a function:

```text
This pins a value that cannot be compared.

  `the steps` (defined at steps.l4:8:1-12)

is of type

  LIST OF FUNCTION FROM NUMBER TO NUMBER

which holds a function. An action written with a value in it accepts only
events carrying that same value, which means comparing the two, and a
function cannot be compared, so no event could ever match this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

`l4 check` does not look inside a record: a rule that names a value of a record type with a function field checks, and the first `#TRACE` of it stops with "Trying to check equality on types that do not support it".

**A function named in an action whose type has a type parameter.** Take this declaration:

```l4
DECLARE Act OF a IS ONE OF
    hand  HAS item  IS AN a
    handm HAS mitem IS A MAYBE OF a
```

and a rule whose `GIVETH` fills the type parameter with a function: `GIVETH A DEONTIC Actor (Act OF (FUNCTION FROM NUMBER TO NUMBER))`.
`l4 check` does not refuse `MUST hand bump` or `MUST handm (JUST step)`, for lambdas `bump` and `step` defined below the rule.
The rule checks, and its first `#TRACE` stops with the same message.
So does a rule whose input has the rule's own type parameter as its type, such as `GIVEN a IS A TYPE` and `v IS AN a`, with `GIVETH A DEONTIC Actor (Act OF a)` and `MUST hand v`, when it is traced with a function.
To write such a rule so that it works, name a placeholder that nothing else in scope uses: ``MUST hand `any function` `` checks, and a trace with any function fulfils it.
Or give the `GIVETH` a type that holds a value, `Act OF NUMBER`, and apply the function in brackets: `MUST hand (bump 3)`, which requires the number that `bump 3` gives, and not `bump`.

**A wrong value in an action whose type has a type parameter.** An argument that does not fit is reported at the argument, as [Argument of the wrong type](#argument-of-the-wrong-type): `label` in a field `IS A NUMBER`, or `price` itself in `handm`'s field `IS A MAYBE OF a`.
If two fields have the same type parameter, as in `pair HAS x IS AN a, y IS AN a`, and two arguments disagree about it, the later one is reported: the `label` of `pair price label`.
Where the rule's `GIVETH` names the type, as `GIVETH A DEONTIC Actor (Act OF NUMBER)` does, the argument that does not fit it is reported wherever it stands: the `label` of `pair label price` as well.
When the argument is a name, bare or in brackets, the message is one of its own: it says the name refers to something already in scope and does not fit there, and ends "There are two ways to fix this": if the thing the name names was meant, the action's type is wrong there, and if a name that stands for anything was meant, it needs a spelling nothing else is using.
A literal, an expression or a name written with `EXACTLY`, such as `"x"`, `(LIST label)` or `(EXACTLY label)`, gets the plain message, "The first argument of function …" (or the second, and so on) "is expected to be of type", without them.
A value that fits its field but makes the action's type differ from the one the rule's `GIVETH` names is reported at the argument in the same way, when the `GIVETH` names a type that holds no function: `MUST hand price`, with `price MEANS 5` and `GIVETH A DEONTIC Actor (Act OF STRING)`, gets the message for a name, and `MUST handm (JUST price)` the plain one.
Where the `GIVETH` names a type that holds a function, as in `Act OF (FUNCTION FROM NUMBER TO NUMBER)`, it is reported on the whole definition instead: "The type of this definition must match its type signature ... namely `DEONTIC OF Actor, Act OF FUNCTION FROM NUMBER TO NUMBER` but is here of type `DEONTIC OF Actor, Act OF NUMBER`".

**Two parts of one rule that do not fit.** In an `RAND` or an `ROR`, and in a `BRANCH`, an operand or a branch whose action does not fit the type the rule's `GIVETH` names is reported where it is, so two that do not fit are two errors, one for each, as a plain action type draws them too: `(PARTY 5 MUST give 1 WITHIN 10) RAND (PARTY 6 MUST give 2 WITHIN 10)` and `BRANCH IF urgent THEN 5 OTHERWISE 6`, with `GIVETH A DEONTIC Actor PAct`.
Before the rule was given its type there, they were one error on the whole definition.
The same two operands inside `LIST (…)`, whose elements are not checked against the type, are still one.

**Values that would compare, but are refused.** A value is refused when its type mentions a function only as a type parameter that no field uses: with `DECLARE Tag OF a HAS label IS A STRING`, a value of type `Tag OF FUNCTION FROM NUMBER TO NUMBER` compares as any `Tag` does, and is refused.
So is a name whose declared type is a `MAYBE OF` a function and whose value is `NOTHING`.
To name such a value, write the constructor out, without `EXACTLY`: `NOTHING`, `EMPTY`, or a constructor with its fields, such as `Tag "x"`.
A value of a type that does not mention a function does not fit, and is an [Argument of the wrong type](#argument-of-the-wrong-type).

A value whose type is not settled in the file is refused in the same way, though it would compare, when the action holds a function, or a type that holds one, where the value is written.
These are `EXACTLY NOTHING` where the action holds a `MAYBE OF` a function, `EXACTLY (LIST)` in a `LIST OF` functions, a value of the file that works for any element type (`` `no items` MEANS EMPTY ``, with `GIVEN a IS A TYPE` and `GIVETH A LIST OF a`) where the action holds a `LIST OF` functions, and `EXACTLY None` of a type `Opt OF a` where it holds an `Opt OF` a function.
Where the value cannot fit at all, as `EXACTLY NOTHING` cannot where the action holds a function itself, the error is [Argument of the wrong type](#argument-of-the-wrong-type).
The bare constructor, `NOTHING`, `None` or `EMPTY` written without the keyword, is a constructor pattern and is not refused.

**A name with no signature, defined below the rule.** A lambda or a constant that has no signature and is defined lower in the file than the rule is refused where the action holds a function.
The error says what the value cannot be, in a message about the place it is written:

```text
This pins a value that cannot be compared.

  bump (defined at later.l4:10:1-5)

is written where the action holds a value of type

  FUNCTION FROM NUMBER TO NUMBER

and a value of that type cannot be compared: it is, or holds, a function.
An action written with a value in it accepts only events carrying that
same value, which means comparing the two, so no event could ever match
this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

The same error is given when such a name is part of a larger value: the first element of a `FOLLOWED BY` pattern, or its rest, a list or a `MAYBE` made of the name (`LIST bump`, `JUST bump`), or an argument of a constructor (`Box later`, for a `Box OF` a function whose field is a `LIST OF` that type parameter).
This holds where the rule's own action type says what the argument holds.
It does not hold where the argument's type is a type parameter that only the rule's `GIVETH` fills: see "A function named in an action whose type has a type parameter" above.
A value whose own type is fully known is judged by that type: a number written where the action holds a function is [Argument of the wrong type](#argument-of-the-wrong-type), as a number can be compared.
A constant defined below the rule is refused with this message too, and not as a type mismatch, although a number can be compared: `MUST scale seven`, with `seven MEANS 7` below the rule.

Where the action holds a number and the name is a lambda defined below the rule, the rule gives no sign that the name is a function.
The rule then draws the note that the name refers to the lambda, and the mistake is reported where the lambda is defined, as [Argument of the wrong type](#argument-of-the-wrong-type).
If an earlier rule has already used the lambda where the action holds a number, the messages at the lambda's definition, and at a later rule that uses it where the action holds a function, name that type, `NUMBER`, and not the lambda's own type.

**A field placeholder spelled like a function.** The same error is given when a field of a record, written as a placeholder in an action, has the spelling of a function in scope, whether the file defines the function or imports it.
The field is a placeholder where it is written, so the name's only other meaning is the function.
A field spelled like a value, a constant of the file or an input of the rule, refers to that value instead, and a value that does not fit there is [Argument of the wrong type](#argument-of-the-wrong-type).
With `IMPORT prelude`, ``MUST `pay invoice` sum`` for a field `sum` is such a case.
When more than one function has the name, as the prelude's two `max` do, the error names each one with its type, and is given once:

```text
This pins a value that cannot be compared.

  max

names each of these functions, and no function can be compared:

  max (defined at prelude.l4:405:1-4) of type FUNCTION FROM MAYBE OF NUMBER AND MAYBE OF NUMBER TO MAYBE OF NUMBER
  max (defined at prelude.l4:304:1-4) of type FUNCTION FROM NUMBER AND NUMBER TO NUMBER

An action written with a value in it accepts only events carrying that
same value, which means comparing the two. Two functions cannot be
compared, so no event could ever match this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

Give the placeholder a name that nothing else in scope uses.
[A name in an action](../regulative/consequences.md#a-name-in-an-action) shows the case.
The positions are those of the prelude's own source, and change when it does.

`l4 check` reports the refusal at the name.
A use of the name in the rule's `PROVIDED` may draw errors of its own, because the name still means the function as well as the placeholder.
If the use means the placeholder, give it a spelling that nothing else in scope uses, as the error says, and write it that way wherever the rule means the placeholder: the refusal and those errors go.

---

<a id="lint-action-pattern-reference"></a>

### A name in an action refers to something in scope

**Note** (severity Information):

```text
In this action, `standard deposit` refers to

  `standard deposit` (defined at lease.l4:4:1-19)

If you wanted a placeholder variable that matches any value, choose a name not already taken.
```

**What you wrote:**

```l4
DECLARE Firm IS ONE OF Acme
DECLARE Act IS ONE OF `pay deposit` HAS amount IS A NUMBER

`standard deposit` MEANS 500

GIVETH A DEONTIC Firm Act
`lease` MEANS
  PARTY Acme
  MUST `pay deposit` `standard deposit`
  WITHIN 10
```

**What it means:** The note is information, and by itself the file checks; it can stand beside another error about the same name, such as [Argument of the wrong type](#argument-of-the-wrong-type) for a value that does not fit where it is written.
A name written as an argument of an action refers to what it names when it names something in scope, so only a payment of 500 fulfils this rule.
The note says which definition the name refers to, and where it is, for a name that refers to a value defined at the top of the file or imported.
When the name has more than one meaning, the note names the one the rule uses, which is the one whose type fits.
It is not given for a name that is the action itself, for an input or another local value, or for an expression in brackets; a name alone in brackets draws it, as the name does without them.
It is not given for a name that is ambiguous, or one that names a function, because each of those is an error of its own: see [Several definitions with the same name](#several-definitions-with-the-same-name) and [A function named in an action](#a-function-named-in-an-action).

**What to do:** Nothing, if the rule says what you meant.
If a placeholder that matches any amount was meant, give it a name that nothing else in scope uses.
[A name in an action](../regulative/consequences.md#a-name-in-an-action) says how a name in an action is read.

---

<a id="lint-deprecated-exactly"></a>

### EXACTLY is deprecated

**Warning:**

```text
EXACTLY is no longer needed here, and it is being retired.
Nothing is broken: the file still checks, runs and exports as before.

A name written in an action already refers to the thing it names, and a
parenthesised expression is already read as an expression. Write

  price

in place of the EXACTLY and this rule means exactly what it means now.
```

**What you wrote:**

```l4
DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF payment HAS amount IS A NUMBER

GIVEN price IS A NUMBER
GIVETH A DEONTIC Party Action
`pay the price` price MEANS
  PARTY Buyer
  MUST payment (EXACTLY price)
  WITHIN 10
```

**What it means:** `EXACTLY` before a name or an expression in an action says to compare an event's value with it.
A name in an action does that without the keyword, and so does an expression in brackets, so the warning says what to write instead.
It is given only for actions of a regulative rule; `EXACTLY` in a `CONSIDER` is not deprecated.
This form of the warning, which says to drop the keyword, is given only when nothing else is wrong with the action: its arguments and the elements of a `FOLLOWED BY` pattern must check, and so must the action's type.
Beside an ambiguous name, a function that cannot be compared, or a value that does not fit where it is written, you see only that error, and not this warning, for any `EXACTLY` in the action, whichever argument or element of a `FOLLOWED BY` pattern the error is in.
An error in the action's `PROVIDED`, `WITHIN`, `HENCE` or `LEST` does not hide the warning.

The warning has three other forms, for the three cases where dropping the keyword would change what the rule requires, or would be refused.
Its first line is then `EXACTLY is being retired, but here it cannot simply be dropped.`, followed by the reason.
The first case is a name after `EXACTLY` that names nothing in scope, so that without the keyword it would be a new name that matches anything.
Say what the name should refer to, or give the placeholder a spelling that says so.
The second case is a name that is both a value and a constructor, so that without the keyword it would be the constructor.
Rename one of the two, so that the name means one thing where it is written.
The keyword can go after that.
The third case is an expression in brackets that, without the keyword, would be read as a pattern that the rule does not mean.
It has two kinds.
In the first, a name that is not read as a reference stands at the start of the brackets, in the arguments of the constructors that lead from the start, at any depth, or in an element of a `FOLLOWED BY`.
Such a name is a constructor with a word of a rule you wrote after it, a name that is both a value and a constructor, a field of a record, or a name that is not defined.
With the keyword the brackets hold an expression; without it they are usually read as a pattern, in which that name stands for the constructor, the field or a new name, and then the rule is refused or means something else.
Keep the keyword, or write the expression without that name in that place; if the name is meant to be defined, define it.
In the second, the brackets start with a name that refers to something and have an argument written with `FOLLOWED BY`, as in `EXACTLY (sumList (price FOLLOWED BY ns))`, or, with a rule that you wrote with words of its own, ``EXACTLY (price `prepended to` (fee FOLLOWED BY ns))``.
A pattern does not read a call with such an argument, so without the keyword the rule is usually refused; keep the keyword, or give the list a name in a `WHERE` and use the name in the call.
A constructor applied to plain arguments, `EXACTLY (Box 3)`, or around a call that starts with a name that refers to something, `EXACTLY (Box (bump price))`, and a `FOLLOWED BY` of such elements, `EXACTLY (price FOLLOWED BY ns)` where `ns` is an input, are advised as before, because the text without the keyword reads the same.
The warning keeps the keyword in two cases where deleting only the keyword would work: when the brackets hold something that a pattern cannot, such as a genitive, and when a name at the start of a phrase is itself in brackets, which the advised text would print without them.
These three forms are given whatever else is wrong with what follows `EXACTLY`.
The first stands beside the error `check/unknown-identifier` for the name.
The second stands beside `check/ambiguous-identifier` when the constructor and the value have the same type, and alone when their types differ and the value is the one that fits.
The third stands alone when the expression checks, and beside its error when it does not.

**How to fix it:** Write the name without `EXACTLY`: `MUST payment price`.
Write an expression in brackets without the keyword: `MUST payment (price PLUS 50)`.

---

## Export

<a id="check-export-clauses-without-given"></a>

### An @export of clauses with no GIVEN

**Error:**

```
`size` is published with @export, but its inputs have no names: add a GIVEN that names and types each one.
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

@export
DECIDE size Red   n IS n
DECIDE size Green n IS n + 1
DECIDE size Blue  n IS 0
```

**What went wrong:** `@export` publishes a rule as a web endpoint, and a request to it supplies each input by name, as a value of that input's type.
A rule written as clauses with patterns and no `GIVEN`, whether one clause or several, has neither.
L4 names its inputs itself, `input 1`, `input 2` and so on, and works out their types from the patterns and the clause bodies, so a request could not say which input a value is for, and there is no declared type to check the value against.
So an `@export` of such a rule is an error, reported at the `@export` line, because that is where the missing `GIVEN` goes.
The error stops the whole file from checking: `l4 run`, the REPL and `l4 batch` refuse the file, the `#EVAL`s of its other rules included, and jl4-service will not deploy it, until you add the `GIVEN` or remove the `@export`.
`@export default` is refused the same way.
Without `@export`, clauses with no `GIVEN` are fine.

**How to fix it:** Add a `GIVEN` below `@export` that names and types each input, in the order the patterns appear, and say what the rule gives back with `GIVETH`:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

@export
GIVEN c IS A Colour
      n IS A NUMBER
GIVETH A NUMBER
DECIDE size Red   n IS n
DECIDE size Green n IS n + 1
DECIDE size Blue  n IS 0
```

The rule is then published with the inputs `c` and `n`.
Or remove the `@export`, if the rule is not meant to be published.

---

<a id="check-export-event-type"></a>

<a id="check-export-function-input"></a>

<a id="check-export-function-result"></a>

<a id="check-export-deontic-type"></a>

<a id="check-export-unsupported-type"></a>

### An @export with an input or result that cannot be sent yet

**Warning:**

```
`who acted` cannot be deployed, because its input `e` is an EVENT.
Take the party, the action and the time as separate inputs, and build the event inside the rule.
```

The first line names the input, or says "its result", and says what the type is.
The second line says what to do about it, and is different for each kind of type.

**What you wrote:**

```l4
DECLARE Party IS ONE OF alice, bob
DECLARE Act IS ONE OF ping, pong

@export Who acted
GIVEN e IS AN EVENT Party Act
GIVETH A Party
`who acted` MEANS
  CONSIDER e
  WHEN EVENT p a n THEN p
```

**What went wrong:** `@export` publishes a rule as a web endpoint, and a request to it supplies each input as a value written in JSON, and the answer comes back as a value written in JSON.
That works for a `NUMBER`, a `BOOLEAN`, a `STRING`, a `DATE`, a `TIME`, a `DATETIME`, a `LIST OF` or a `MAYBE` of those, and a type that you declare as a record or as an enumeration of those.
It does not work yet for these, so an `@export` of a rule that takes or returns one gets a warning at the `@export` line, and the rule is not deployed:

| the input or result is...                                        | the warning says                                                          |
| ---------------------------------------------------------------- | ------------------------------------------------------------------------- |
| an [EVENT](../regulative/EVENT.md)                               | `an EVENT`                                                                |
| a `DEONTIC`, a contract rule                                     | `a DEONTIC, a contract rule`                                              |
| a `FUNCTION FROM ... TO ...`                                     | `a function`                                                              |
| a type variable, in a rule that works for any type               | ``of the type variable `...`, so the rule is generic``                    |
| a type itself, as in `GIVEN a IS A TYPE`                         | `a type, so the rule is generic`                                          |
| a result with no `GIVETH`, whose type L4 cannot work out         | `of a type that L4 could not work out from the rule`                      |
| any other built-in type that has no JSON form yet                | ``of the type `...` ``                                                    |
| a record with a field of one of those types                      | ``of a record type `...` whose field `...` is ...``                       |
| a type with a constructor that has a field of one of those types | ``of a type `...` whose constructor `...` has a field `...` that is ...`` |
| a `LIST OF` one of those types                                   | `a list whose elements are each ...`                                      |
| a `MAYBE` of one of those types                                  | `a MAYBE whose value is ...`                                              |
| an `EITHER` with one of those types on one side                  | `an EITHER one of whose sides is ...`                                     |

The same goes for one of those types named through a type that you declared as another name for it.
A type that you declare to take a type (`DECLARE Box a HAS ...`) has no JSON form when what it is given has none, whether or not it uses it: `Box OF (FUNCTION FROM NUMBER TO NUMBER)` is refused, and the warning says ``of the type `Box`, given a function``.
A rule that builds or reads an `EVENT` inside its body, and does not name one in its inputs or its result, is published as usual.

A rule that gives back a `DEONTIC` is a contract: it says who must do what by when.
Contract rules cannot be deployed yet, so an `@export` of a contract rule gets this warning too, whether the result is the `DEONTIC` itself or holds one.
A contract rule that is refused is still evaluated where you write it, so its `#EVAL` and `#EVALTRACE` results still show.

It is a warning, so the rest of the file is not affected: `l4 check` and `l4 run` print it and still exit with status 0, the editor still shows the results of the file's `#EVAL`s and `#EVALTRACE`s, the refused rule's own included, and **Deploy** stays on.
The deploy preview, `l4 deploy`, `l4 batch`, `jl4-schema` and the service leave the rule out and deploy the file's other rules.
`l4 deploy` lists each rule it left out under `Left out`, with its file and reason, and exits with status 0; with `--json`, they are in a `refused` list.
The service gives the same reasons in a `refusedExports` field of the deployment's status, and a call to the left-out rule gets a `404` that says why.
If the deployment also exports a rule whose name matches it and that can be sent (in another file, or in the same file under a name a call addresses the same way, such as `` `who-acted` `` beside `` `who acted` ``), the service serves that one under the name: the entry in `refusedExports` carries `"nameServed": true`, and `l4 deploy` says that the name is still served.
When every exported rule of the deployment, in the file and in the files it imports, is refused, nothing is deployed, and `l4 deploy` prints the reasons and exits with status 1.
`@export default` is refused the same way.

**How to fix it:** Take the parts of the event as separate inputs, and build the event inside the rule if it needs one.
A helper that is not published can still take an `EVENT`:

```l4
DECLARE Party IS ONE OF alice, bob
DECLARE Act IS ONE OF ping, pong

GIVEN e IS AN EVENT Party Act
GIVETH A NUMBER
`event time` MEANS
  CONSIDER e
  WHEN EVENT p a n THEN n

@export When it happened
GIVEN who IS A Party
      what IS AN Act
      time IS A NUMBER
GIVETH A NUMBER
`when it happened` MEANS `event time` (EVENT who what time)
```

For a function, pass the values it would work on, and apply the function inside the rule.
For a contract rule, remove the `@export`.
For a generic rule, one written with `GIVEN a IS A TYPE`, write the type it is used at in its `GIVEN` and `GIVETH`, or publish a small rule that calls it at that type.

When the input is an `ASSUME` that the rule reads, and not a `GIVEN`, the second line says what to do with the `ASSUME`:

- It is a function, takes inputs of its own, or has another type in the table: "Define `g` with a DECIDE or MEANS instead of assuming it."
- Its type is itself assumed, or is a type variable: "Use a NUMBER, BOOLEAN, STRING, DATE, TIME, DATETIME, a LIST or MAYBE of those, or a record or enumeration of them."
- It stands for a value of any type, as a placeholder: "`g` stands for a value of any type, so it is a placeholder and not an input. Define `g` with REFUSE instead of assuming it."

[ASSUME and @export](../types/ASSUME.md#when-an-assume-keeps-a-rule-from-deploying) shows each fix with an example.

---

<a id="lint-export-untyped-given"></a>

### An @export with an input that has no written type

**Warning:**

```
`is it positive` is published with @export, but its input `n` has no written type.
Write one in the GIVEN, so that the schema says what to send.
```

**What you wrote:**

```l4
@export Is it positive
GIVEN n
GIVETH A BOOLEAN
`is it positive` MEANS n > 0
```

**What went wrong:** `@export` publishes a rule as a web endpoint, and the schema of that endpoint tells a caller what to send for each input.
A `GIVEN` with no `IS A` has no written type, so the schema is not told what to send for it.
This is a warning, not an error: the rule is still published, the file still checks, and `l4 check` and `l4 run`, which both print it, do not fail on it.

**How to fix it:** Write the type in the `GIVEN`:

```l4
@export Is it positive
GIVEN n IS A NUMBER
GIVETH A BOOLEAN
`is it positive` MEANS n > 0
```

---

<a id="check-export-assume-reached"></a>

### An @export that reaches an ASSUME it cannot be given

**Warning:**

```
`scaled again` cannot be deployed, because it reaches the ASSUME `rate` through `scaled`.
An @export supplies an ASSUME only from its own file, and only where its own body reads it. Pass `rate` in as a GIVEN.
```

When the `ASSUME` is further away, the first line names the functions in order: "through `middle`, then `inner`".
When the exported function itself reads an `ASSUME` that an imported file declares, the first line says "it reads the ASSUME `rate`, which an imported module declares".

**What you wrote:**

```l4
ASSUME rate IS A NUMBER

GIVEN n IS A NUMBER
GIVETH A NUMBER
`scaled` n MEANS n TIMES rate

@export Scaled again
GIVEN n IS A NUMBER
GIVETH A NUMBER
`scaled again` n MEANS `scaled` n
```

**What went wrong:** a request gives values only to the `ASSUME`s that the exported rule's own body reads, from its own file.
`scaled` is another rule, so it gets no value for `rate`, and would stop with "I needed to know the value of … but it is an assumed term".
The same holds for an `ASSUME` that an imported file declares, and for a rule that reads an `ASSUME` itself and also through another rule.
So the rule is not deployed, as for [an input or result that cannot be sent](#an-export-with-an-input-or-result-that-cannot-be-sent-yet): the file still checks and runs, and the deploy leaves the rule out and deploys the file's other rules.

**How to fix it:** Pass the value in as a `GIVEN`, to the exported rule and to each rule between it and the place that needs the value:

```l4
GIVEN n IS A NUMBER
      rate IS A NUMBER
GIVETH A NUMBER
`scaled` n rate MEANS n TIMES rate

@export Scaled again
GIVEN n IS A NUMBER
      rate IS A NUMBER
GIVETH A NUMBER
`scaled again` n rate MEANS `scaled` n rate
```

If a `GIVEN` of the type of the `ASSUME` would be refused too, the second line of the warning says what to do instead.
For an `ASSUME` that is a function, whether its type is `FUNCTION FROM … TO …` or it takes inputs of its own, it says to define it:

```
`apply it` cannot be deployed, because it reaches the ASSUME `the test` through `passes`.
An @export supplies an ASSUME only from its own file, and only where its own body reads it; it does not take a function as an input. Define `the test` with a DECIDE or MEANS instead of assuming it.
```

A function cannot be sent as JSON, so it cannot be passed in as a `GIVEN` either: [an @export with an input of function type is left out too](#an-export-with-an-input-or-result-that-cannot-be-sent-yet).
Write the function out where you now assume it, and the rule deploys:

```l4
GIVEN n IS A NUMBER
GIVETH A BOOLEAN
`the test` n MEANS n > 0

GIVEN n IS A NUMBER
GIVETH A BOOLEAN
`passes` n MEANS `the test` n

@export Apply the test
GIVEN n IS A NUMBER
GIVETH A BOOLEAN
`apply it` n MEANS `passes` n
```

For the other kinds of `ASSUME`, the second line ends like this:

- An `EVENT`, a `DEONTIC`, or a record with a function in a field: the reason, then "Define `r` with a DECIDE or MEANS instead of assuming it."
- A type that is itself assumed, or a type variable: the reason, then "Give `c` a type that can be sent, and pass it in as a GIVEN."
- A placeholder that stands for a value of any type: "`TBD` stands for a value of any type, so it is a placeholder and not an input. Define `TBD` with REFUSE instead of assuming it."

[ASSUME and @export](../types/ASSUME.md#when-an-assume-keeps-a-rule-from-deploying) shows each fix with an example.

Or remove the `@export`, if the rule is not meant to be published.

---

<a id="check-export-assume-untyped-input"></a>

### An @export that reads an ASSUME with no written type

**Warning:**

```
`add the rate` cannot be deployed, because it reads the ASSUME `rate`, which has no written type.
A request has to supply it, and nothing says what kind of value to send. Write its type after IS A: ASSUME `rate` IS A <type>.
```

**What you wrote:**

```l4
ASSUME rate

@export Add the rate
GIVEN n IS A NUMBER
GIVETH A NUMBER
`add the rate` n MEANS n PLUS rate
```

**What went wrong:** `@export` publishes each `ASSUME` that the exported rule reads as an input, and a request supplies it.
`rate` has no type after `IS A` and no `GIVETH` above it, so nothing says what to send for it, and the rule could not use what a request sends.
So the rule is not deployed, as for [an input or result that cannot be sent](#an-export-with-an-input-or-result-that-cannot-be-sent-yet): the file still checks, and the deploy leaves the rule out and deploys the file's other rules.

**How to fix it:** Write the type:

```l4
ASSUME rate IS A NUMBER

@export Add the rate
GIVEN n IS A NUMBER
GIVETH A NUMBER
`add the rate` n MEANS n PLUS rate
```

If the rule applies the `ASSUME` to something, as in `rate n`, the `ASSUME` is a function, and the warning is [the one for an input of function type](#an-export-with-an-input-or-result-that-cannot-be-sent-yet).
