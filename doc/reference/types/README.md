# Types

Every value in L4 has a type, and the type checker makes sure each rule is given and returns values of the right types.
L4 has a few built-in types, and `DECLARE` makes new ones: records, enumerations and synonyms.
Types are usually inferred, but writing them in `GIVEN` and `GIVETH` makes rules easier to read.

## Pages

- [DECLARE](DECLARE.md): records, enumerations, type synonyms, opaque types, parameterised types, `A`/`AN` and type expressions
- [ASSUME (deprecated)](ASSUME.md): the older spelling of an input, an opaque type or a refusal, and what to write instead
- [TYPICALLY](TYPICALLY.md): removed; the error it draws and what to write instead
- [Defaults without `TYPICALLY`](defaults-without-typically.md): what to write instead of `TYPICALLY` and `WITHAL`, both removed, and what has no replacement
- [BUT WITH](record-update.md): a copy of a record with some fields changed
- [WITHAL](WITHAL.md): removed; the error it draws and what to write instead
- [FOR ALL](for-all.md): type variables in the type of a function the section takes in
- [Coercions](coercions.md): converting between types (`TOSTRING`, `TONUMBER`, `TODATE`, `AS STRING` and others)

## Built-in types

| Type       | Values                                                                                                                            |
| ---------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `NUMBER`   | exact numbers, whole or fractional: `42`, `-17`, `3.14`, `5.4%` (= `0.054`), `100_000`                                            |
| `STRING`   | text in double quotes: `"Hello"`; `\"`, `\\` and `\n` are escapes                                                                 |
| `BOOLEAN`  | `TRUE` and `FALSE`                                                                                                                |
| `DATE`     | a calendar date, without a time zone, made with `Date 15 1 2025` from [daydate](../libraries/daydate.md), or parsed with `TODATE` |
| `TIME`     | a time of day, without a date or time zone; see [time](../libraries/time.md)                                                      |
| `DATETIME` | a point in time with a time zone; see [datetime](../libraries/datetime.md)                                                        |

- Arithmetic on `NUMBER` is exact: `10 / 4` is `2.5`, not a rounded value.
- In a number, underscores between digits are ignored: `100_000` is `100000`. A number must start with a digit and must not end with an underscore.
- `TRUE` and `FALSE` are written in capitals.

## Lists, optional values and choices

These built-in types take another type as a parameter.

| Type         | Values                                                        | Example file                           |
| ------------ | ------------------------------------------------------------- | -------------------------------------- |
| `LIST OF a`  | `LIST 1, 2, 3`, `EMPTY`, `1 FOLLOWED BY EMPTY`                | [list-example.l4](list-example.l4)     |
| `MAYBE a`    | `JUST 42` when there is a value, `NOTHING` when there is none | [maybe-example.l4](maybe-example.l4)   |
| `EITHER a b` | `LEFT "error"` or `RIGHT 42`                                  | [either-example.l4](either-example.l4) |

L4 has no null value inside a rule: a value that may be missing has a `MAYBE` type, and [CONSIDER](../control-flow/CONSIDER.md) handles both cases.
A case sent to `l4 batch` or to the decision service may carry a `null`, which means "not known": it is refused for a fact that is not a `MAYBE`, and is `NOTHING` for one that is (see [Facts a case leaves out](../../tutorials/getting-started/l4-cli/batch.md#facts-a-case-leaves-out)).
Functions on these types, and the `PAIR` and `Dictionary` types, are in the [prelude](../libraries/prelude.md).

## Events and regulative rules

These built-in types take the type of the parties and the type of the actions as their two parameters.

| Type                   | Values                                                                                                                           |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `DEONTIC party action` | a regulative rule: an obligation, permission or prohibition, or `FULFILLED` or `BREACH`; see [DEONTIC](../regulative/DEONTIC.md) |
| `EVENT party action`   | that a party did an action at a time (a `NUMBER`): `EVENT Seller delivery 2`; see [EVENT](../regulative/EVENT.md)                |

## Records and enumerations

A record has named fields; an enumeration has a fixed list of values, each of which can carry fields. Both are made with [DECLARE](DECLARE.md).
Examples: [record-example.l4](record-example.l4), [enum-example.l4](enum-example.l4).

## Opaque types

A type that is named but not described: no fields, no alternatives, no body.
Written as a `DECLARE` with nothing after the name. Example: [opaque-example.l4](opaque-example.l4).

- It is distinct from every other type, so arguments cannot be swapped by mistake.
- There is no way to write a value down; values arrive as inputs.
- Typical uses: `Applicant`, `Premises`, and other parties or things a rule must tell apart without needing their internals.
- It replaces the older `ASSUME TypeName IS A TYPE` spelling. See [opaque types](DECLARE.md#opaque-types).

## Functions

A function is a value too. Its type is written `FUNCTION FROM Type1 AND Type2 TO Result`, so a function can be an input of another function.
Example: [function-type-example.l4](function-type-example.l4).

## Type parameters and inference

A function or a type can work for any type, with a type parameter (`GIVEN a IS A TYPE`; see [GIVEN and GIVETH](../functions/GIVEN.md#type-parameters)).
Example: [polymorphic-example.l4](polymorphic-example.l4).

A rule that works for any type must write all its types: its `GIVETH`, and the type of each input.
L4 refuses it when one is left out, and says which.
An ordinary rule, one with no type parameter, may leave `GIVETH` or an input's type out, and L4 infers it from the rule.
Example: [type-inference-example.l4](type-inference-example.l4).
Do not leave the types out of an ordinary rule that a rule working for any type calls with a value of its type parameter: that call fixes the ordinary rule's types to the type parameter, and L4 then refuses its use at any other type.
Give such a rule a type parameter of its own and write all its types; a fixed type does not fit the call ([the error and its fix](../errors/README.md#a-rule-with-no-types-written-used-inside-one-that-works-for-any-type)).
If it is meant for one type only, the call inside the rule that works for any type is the mistake.

## Comparison with other languages

| L4                    | Haskell              | Other languages           |
| --------------------- | -------------------- | ------------------------- |
| `DECLARE T HAS ...`   | `data T = T { ... }` | struct, class, record     |
| `DECLARE T IS ONE OF` | `data T = A \| B`    | enum, union, sealed class |
| `GIVEN … GIVETH`      | `a -> b`             | function signature        |
| `MAYBE T`             | `Maybe T`            | Optional, nullable        |
| `LIST OF T`           | `[T]`                | array, list               |
| `CONSIDER`            | `case … of`          | switch, match             |
| `BRANCH`              | guards               | if-else-if chain          |
| `WHERE`, `LET … IN`   | `where`, `let … in`  | local variables           |
| `'s`                  | record field         | `.field`                  |

How the type system works, formally: [Type theory](../../concepts/type-system/type-theory.md). Why types matter for legal rules: [Types as legal categories](../../concepts/type-system/algebraic-types.md).
