# UNLESS

`UNLESS` states an exception: `A UNLESS B` means `A AND NOT B`.
It binds more loosely than `AND` and `OR`, so the exception applies to the whole condition before it, as "unless" does in legal text.

## Syntax

```text
condition UNLESS exception
```

**Example file:** [unless-example.l4](unless-example.l4)

## Truth table

| A     | B     | A UNLESS B |
| ----- | ----- | ---------- |
| TRUE  | TRUE  | FALSE      |
| TRUE  | FALSE | TRUE       |
| FALSE | TRUE  | FALSE      |
| FALSE | FALSE | FALSE      |

## Example

"The applicant is eligible if they are a citizen and have resided here for 5 years, unless they have been disqualified."

```l4
§ `Legal exception pattern`
    GIVEN `is a citizen` IS A BOOLEAN
          `resided for 5 years` IS A BOOLEAN
          `been disqualified` IS A BOOLEAN

DECIDE `is eligible` IF
      `is a citizen`
  AND `resided for 5 years`
  UNLESS `been disqualified`
```

This means `` (`is a citizen` AND `resided for 5 years`) AND NOT `been disqualified` ``.

## Precedence

| Written                | Means                     |
| ---------------------- | ------------------------- |
| `a AND b UNLESS c`     | `(a AND b) AND NOT c`     |
| `a OR b UNLESS c`      | `(a OR b) AND NOT c`      |
| `a IMPLIES b UNLESS c` | `a IMPLIES (b AND NOT c)` |
| `a UNLESS b IMPLIES c` | `a AND NOT (b IMPLIES c)` |

`UNLESS` and `IMPLIES` share the lowest precedence and group to the right, so put parentheses around the part you mean when both appear.
Without `UNLESS`, the first two rows need parentheses: `(a OR b) AND NOT c`.

## UNLESS with nothing before it

`UNLESS b` at the start of an expression, with no left operand, means `NOT b`.
It is `a UNLESS b` with the `a` left out: a missing left operand takes the identity of `AND`, which is `TRUE`, and `TRUE AND NOT b` is `NOT b`.

`UNLESS` keeps its low precedence there, so it negates the whole group that follows it, where `NOT` takes only the next operand:

| Written             | Means               |
| ------------------- | ------------------- |
| `UNLESS a`          | `NOT a`             |
| `UNLESS a AND b`    | `NOT (a AND b)`     |
| `UNLESS a OR b`     | `NOT (a OR b)`      |
| `NOT a AND b`       | `(NOT a) AND b`     |
| `UNLESS a UNLESS b` | `NOT (a AND NOT b)` |

The layout rules are those of the infix form, which this one stands for.
A connective on a later line that starts in the same column as `UNLESS`, or further right, is inside the group.
One that starts further left ends it: `(UNLESS a) OR b`.

A bare `UNLESS` is read only where an expression starts: at the start of a rule's body, inside brackets, after `IF`, `THEN` or `ELSE`, or on its own line as the first line of a body. After an operand, `UNLESS` is the infix form and needs an operand of its own, so `a AND UNLESS b` is a parse error. Write `a UNLESS b` or `a AND (UNLESS b)`.

The last cases of [unless-example.l4](unless-example.l4) check these.

## Related pages

- [AND, OR, NOT, IMPLIES](logical.md)
- [Operators: Precedence](README.md#precedence)
- [Exceptions and defaults](../../concepts/legal-modeling/default-reasoning.md): modelling exceptions in legal rules
