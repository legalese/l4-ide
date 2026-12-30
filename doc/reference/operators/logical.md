# AND, OR, NOT, IMPLIES

The logical operators combine BOOLEAN values.

## Forms

| Operator  | Symbol | Asyndetic | Meaning                                |
| --------- | ------ | --------- | -------------------------------------- |
| `AND`     | `&&`   | `...`     | both are TRUE                          |
| `OR`      | `\|\|` | `..`      | at least one is TRUE                   |
| `NOT`     |        |           | the opposite                           |
| `IMPLIES` | `=>`   |           | if the first is TRUE, so is the second |

The word and the symbol mean the same and can be mixed. For `...` and `..`, see [Operators: Asyndetic AND and OR](README.md#asyndetic-and-and-or).
For exceptions ("… unless …"), see [UNLESS](UNLESS.md).

**Example files:** [and-example.l4](and-example.l4), [or-example.l4](or-example.l4), [not-example.l4](not-example.l4), [implies-example.l4](implies-example.l4)

## Truth table

| A     | B     | A AND B | A OR B | NOT A | A IMPLIES B |
| ----- | ----- | ------- | ------ | ----- | ----------- |
| TRUE  | TRUE  | TRUE    | TRUE   | FALSE | TRUE        |
| TRUE  | FALSE | FALSE   | TRUE   | FALSE | FALSE       |
| FALSE | TRUE  | FALSE   | TRUE   | TRUE  | TRUE        |
| FALSE | FALSE | FALSE   | FALSE  | TRUE  | TRUE        |

## AND

```l4
GIVEN age IS A NUMBER
      `has a licence` IS A BOOLEAN
GIVETH A BOOLEAN
`may drive` age `has a licence` MEANS age >= 16 AND `has a licence`
```

AND evaluates lazily: if the first operand is `FALSE`, the second is not evaluated.

In a trace (`#EVALTRACE`, or the reasoning a service returns), an AND appears as itself, with its first operand and that operand's value beneath it.
When the second operand was needed it follows: in `#EVALTRACE` it is the next step, at the AND's own level, and in a service's reasoning it is the AND's last child.
A second operand that was not needed does not appear.
If the first operand is written as plain `TRUE` or `FALSE`, the trace does not show it, because its value is already in the rule.
The [#EVALTRACE](../syntax/README.md#evaltrace) entry shows one such trace in full.

A rule that calls itself without end through the second operand, such as `loop n MEANS TRUE AND loop n`, runs until it is stopped, as one that calls itself through an `IF`'s branch does.

### When AND's first operand is not known

The first operand may depend on a fact nobody has supplied yet, such as a section `GIVEN` the case leaves out.
Then AND looks at the second operand too.
If the second is `FALSE`, the answer is `FALSE`, whatever the missing fact turns out to be: `x AND FALSE` is `FALSE`.
Otherwise the answer is not known yet, and asking for it stops and names every fact it is waiting for, here both `x` and `y`:

```
#EVAL x AND y
```

```
I could not continue evaluating, because I needed to know the values of
  x
  y
but they are assumed terms.
```

If the second operand stops with an error or a refusal, or takes more than the 250,000 steps evaluation allows over a missing fact, the answer is still reported as waiting for the first operand's facts, because those decide whether the second operand matters at all.
Nor does the second operand do anything outside the rule while the first is not known: a `RECORD`, a `FETCH` or `POST`, or a read of the environment with `ENV` there stops evaluation instead, and the answer is reported the same way.

## OR

```l4
GIVEN `is an employee` IS A BOOLEAN
      `is a contractor` IS A BOOLEAN
GIVETH A BOOLEAN
`may enter` `is an employee` `is a contractor` MEANS `is an employee` OR `is a contractor`
```

OR evaluates lazily: if the first operand is `TRUE`, the second is not evaluated.

In a trace (`#EVALTRACE`, or the reasoning a service returns), an OR appears as itself, with its first operand and that operand's value beneath it.
When the second operand was needed it follows: in `#EVALTRACE` it is the next step, at the OR's own level, and in a service's reasoning it is the OR's last child.
A second operand that was not needed does not appear.
If the first operand is written as plain `TRUE` or `FALSE`, the trace does not show it, because its value is already in the rule.

A rule that calls itself without end through the second operand, such as `loop n MEANS FALSE OR loop n`, runs until it is stopped, as one that calls itself through an `IF`'s branch does.

### When OR's first operand is not known

The first operand may depend on a fact nobody has supplied yet, such as a section `GIVEN` the case leaves out.
Then OR looks at the second operand too.
If the second is `TRUE`, the answer is `TRUE`, whatever the missing fact turns out to be: `x OR TRUE` is `TRUE`.
Otherwise the answer is not known yet, and asking for it stops and names every fact it is waiting for, as [AND](#when-ands-first-operand-is-not-known) does.
If the second operand stops with an error or a refusal, or takes more than the 250,000 steps evaluation allows over a missing fact, the answer is still reported as waiting for the first operand's facts.
Nor does the second operand do anything outside the rule while the first is not known, as with [AND](#when-ands-first-operand-is-not-known).

## NOT

`NOT` turns TRUE into FALSE and FALSE into TRUE.
In legal rules it typically encodes a negative requirement ("has no criminal record", "is not disqualified") and pairs with AND and OR to express exceptions.
For an exception to a whole condition, see also [UNLESS](UNLESS.md): `p AND NOT q` can be written `p UNLESS q`, which often reads closer to the legal source text. `UNLESS q` on its own means `NOT q`, but with `UNLESS`'s low precedence: `UNLESS a AND b` is `NOT (a AND b)`.

In a trace (`#EVALTRACE`, or the reasoning a service returns), a NOT appears as itself, with its operand and that operand's value beneath it (unless the operand is written as plain `TRUE` or `FALSE`).

### How far does NOT reach?

`NOT` takes the thing right after it, together with any comparison, arithmetic or function call that thing is part of. It does not take an `AND`, `OR`, `IMPLIES` or `UNLESS`. So

```
NOT a AND b
```

means `(NOT a) AND b`: "not a, and b", which is how it reads aloud. The same goes for `OR` and `IMPLIES`, and wherever the `NOT` stands in a line: `x AND NOT y AND z` means `x AND (NOT y) AND z`.

To negate a whole group, put brackets round the group:

```l4
-- NOT takes only a
GIVEN a IS A BOOLEAN, b IS A BOOLEAN
`not a, and b` a b MEANS NOT a AND b

-- the whole of "a and b" is negated
GIVEN a IS A BOOLEAN, b IS A BOOLEAN
`not both` a b MEANS NOT (a AND b)
```

**Example file:** [not-example.l4](not-example.l4)

The placement is the one Python gives `not`: looser than comparisons and arithmetic, tighter than `and` and `or`.
It was ruled on 2026-12-17 (R-NOT-2, [SET-OPERATORS-SPEC §18.4](../../../specs/todo/SET-OPERATORS-SPEC.md)).
This page describes the `unstable` prerelease track.
The stable release, `main`, has [an older rule](#an-older-rule), as of 2026-12-17.

With `a` and `b` both FALSE, so that the two readings give different answers:

| what you write                     | what it means   | answer  |
| ---------------------------------- | --------------- | ------- |
| `NOT a AND b`                      | `(NOT a) AND b` | `FALSE` |
| `NOT (a) AND b`                    | `(NOT a) AND b` | `FALSE` |
| `(NOT a) AND b`                    | `(NOT a) AND b` | `FALSE` |
| `NOT (a AND b)`                    | `NOT (a AND b)` | `TRUE`  |
| `NOT a` / `AND b` on the next line | `(NOT a) AND b` | `FALSE` |

The next line may start in any column: where it starts decides how the connectives group with one another, as [it does for any expression](#several-lines), and never whether the `NOT` takes them.

#### What `NOT` still takes

A comparison, arithmetic and a function call are tighter than `NOT`, so the `NOT` negates all of them:

```l4
GIVEN n IS A NUMBER
`is not zero` n MEANS NOT n EQUALS 0

GIVEN n IS A NUMBER
`is not three` n MEANS NOT n PLUS 1 EQUALS 4
```

Both mean what they say: `NOT (n EQUALS 0)` and `NOT ((n PLUS 1) EQUALS 4)`. A comparison on the next line, further right than the `NOT`, is part of it too. One in the `NOT`'s own column, or further left, belongs to the expression around the `NOT` instead.

`NOT` may be repeated: `NOT NOT a AND b` means `(NOT (NOT a)) AND b`.

#### A label before the thing it negates

Encoded statutes mark each paragraph with its citation, joined to it by `...` (see [Asyndetic AND and OR](README.md#asyndetic-and-and-or)):

```l4
GIVEN x IS A BOOLEAN
`not excused` x MEANS NOT "(3)" ... x
```

A string directly after `NOT` stays inside the `NOT`, together with everything its connective joins: this is `NOT ("(3)" ... x)`. Without that rule it would be `(NOT "(3)") ... x`, which is FALSE whatever `x` is, because a label is TRUE in an `AND`. What the connective joins runs across lines and includes a block indented under the label, so `NOT "(3)"` with `... a` and `... b` on the lines below it is `NOT ("(3)" ... a ... b)`; a bracket that opens on the `NOT`'s line and closes on later lines is one operand, and the label's node whole. The lines that follow are grouped by their layout, as they are anywhere else, so an `OR` indented under `... a` is part of that block: `NOT "(3)"` with `... a` and, further right, `OR b` below it is `NOT ("(3)" ... (a OR b))`. On the `NOT`'s own line a connective looser than the label's is outside: after `...`, which is `AND`, the `OR` in `NOT "(3)" ... x OR y` is not joined, and this is `(NOT ("(3)" ... x)) OR y`. The label may be in brackets, as in `NOT ("(3)") ... x`. The rule covers `AND`, `OR`, `IMPLIES` and `UNLESS` written between the label and its node as well, and a run of labels: `NOT "(a)" ... "(1)" ... x` is `NOT ("(a)" ... "(1)" ... x)`. A `NOT` with no label is tight.

#### An older rule

Before R-NOT-2, `NOT` did not rank with the other operators: it took every operator that stood to its right, wherever it stood in the line, up to a connective that began in the `NOT`'s own column or further left.
The stable release, `main`, still reads it so, as of 2026-12-17.

- On one line, `NOT a AND b` would read as `NOT (a AND b)`. From build 114 `main` refuses a `NOT` followed on its own line by `AND`, `OR` or `IMPLIES` for that reason (`check/negation-reaches-over-connective`). Builds up to 113 accept it and read it as `NOT (a AND b)`, with no message.
- On several lines the columns decide, on `main` as before: a connective that starts further right than the `NOT` is inside it, and one that starts in the `NOT`'s column or further left is not.

What changes meaning between the two is a `NOT a` with an `AND`, `OR`, `IMPLIES` or `UNLESS` on a later line that starts further right than the `NOT`.
On `main` that connective is inside the `NOT`; on `unstable` it is outside.
`unstable` warns on every such `NOT` (`lint/not-reach-changed`) and shows both readings; see [A NOT with a connective on a deeper line](../errors/README.md#a-not-with-a-connective-on-a-deeper-line).
The warning is a one-release transition aid.

Two rare layouts change meaning too, and neither `main` nor `unstable` says so ([#1597](https://github.com/legalese/l4-ide/issues/1597)):

- `NOT a AND b` on one line, before a `WHERE` that starts further right than the `NOT`;
- a `NOT` before a comparison of two conditions and a connective, such as `NOT a EQUALS b AND` with `c` on the next line.

To mean the same on both, write the brackets: `NOT (a AND b)` for the group, `(NOT a) AND b` for the single operand.

## IMPLIES

`A IMPLIES B` is FALSE only when `A` is TRUE and `B` is FALSE. It means the same as `(NOT A) OR B`: "if A, then B".

It can be written `NOT A OR B`, since `NOT` takes only `A` (see [How far does NOT reach?](#how-far-does-not-reach)). Write `NOT (A OR B)` for the negation of the whole, a different rule, which disagrees with IMPLIES on half its inputs.

```l4
GIVEN age IS A NUMBER
      `has parental consent` IS A BOOLEAN
GIVETH A BOOLEAN
`consent rule is met` age `has parental consent` MEANS
  age < 18 IMPLIES `has parental consent`
```

`IMPLIES` groups to the right: `a IMPLIES b IMPLIES c` means `a IMPLIES (b IMPLIES c)`.

IMPLIES evaluates lazily: if A is FALSE, the rule does not apply, the answer is TRUE, and B is not evaluated.
In a trace (`#EVALTRACE`, or the reasoning a service returns), an IMPLIES appears as itself, with A and its value beneath it, unless A is written as plain `TRUE` or `FALSE`.
When B was needed it follows: in `#EVALTRACE` it is the next step, at the IMPLIES's own level, and in a service's reasoning it is the IMPLIES's last child.

If A depends on a fact nobody has supplied yet, the answer waits for that fact whatever B is: even `x IMPLIES TRUE` stops and names `x`, because whether the rule applies at all is still open.
Asking for the answer names every fact it is waiting for, from A and from B, as [AND](#when-ands-first-operand-is-not-known) does.

## Several lines

A long condition can be written one operand per line, with the operator at the start of each line:

```l4
GIVEN age IS A NUMBER
      income IS A NUMBER
      `has a criminal record` IS A BOOLEAN
GIVETH A BOOLEAN
`is eligible` age income `has a criminal record` MEANS
      age >= 18
  AND income > 30000
  AND NOT `has a criminal record`
```

When the operators are in one column, the usual [precedence](README.md#precedence) applies.
An operator written further left than the lines above it applies to all of them together:

```l4
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
      c IS A BOOLEAN
GIVETH A BOOLEAN
`grouped by layout` a b c MEANS
         a
      OR b
  AND    c
```

This means `(a OR b) AND c`; on one line, `a OR b AND c` means `a OR (b AND c)`.

The same rule groups `PLUS`, `MINUS`, `TIMES`, `DIVIDED BY` and `MODULO` over several lines, where it can change an amount.
`l4 check` warns of that: see [A sum over several lines](arithmetic/README.md#a-sum-over-several-lines).

## Evaluation order

The left operand is evaluated first, and the right one only when it is needed: `FALSE AND x` is FALSE, `TRUE OR x` is TRUE and `FALSE IMPLIES x` is TRUE without looking at `x`.

## Related pages

- [UNLESS](UNLESS.md): exceptions
- [Operators](README.md): precedence and asyndetic forms
- [IF](../control-flow/IF.md): use a condition to choose a value
