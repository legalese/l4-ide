# negation-as-failure

Turns a yes/no fact that may not be known yet into a plain yes or no. Import it with ``IMPORT `negation-as-failure` ``; the backticks are needed because the name has hyphens. It loads the [prelude](prelude.md) too.

**Example:** [negation-as-failure-example.l4](negation-as-failure-example.l4)

## Facts that may not be known

A yes/no fact that may not be known has the type `MAYBE BOOLEAN`, with three possible values:

| Value        | Meaning           |
| ------------ | ----------------- |
| `JUST TRUE`  | shown to be true  |
| `JUST FALSE` | shown to be false |
| `NOTHING`    | not known (yet)   |

A rule usually needs a plain `BOOLEAN`. The three functions below give one. They differ only in how they treat `NOTHING`.

## Functions

Each takes `x`: MAYBE BOOLEAN and gives a BOOLEAN.

| Function     | TRUE when              | `JUST TRUE` | `JUST FALSE` | `NOTHING` |
| ------------ | ---------------------- | ----------- | ------------ | --------- |
| `holds x`    | `x` is shown true      | TRUE        | FALSE        | FALSE     |
| `naf x`      | `x` is not shown true  | FALSE       | TRUE         | TRUE      |
| `presumed x` | `x` is not shown false | TRUE        | FALSE        | TRUE      |

## Which one to use

- **`holds`:** the fact counts only once it is shown, such as a condition the claimant must prove. Not known counts as no.
- **`naf`:** the opposite of `holds`. It is TRUE until the fact is shown, such as a breach that stands until on-time filing is shown. The name is short for "negation as failure": failing to show the fact counts as its denial.
- **`presumed`:** the fact counts unless it is shown false, such as a presumption of good faith. Not known counts as yes.

`naf x` gives the same answer as `NOT (holds x)`.

## In rendered documents

When `l4 render` or the VS Code Render tab writes a rule that uses these functions, each call reads as a phrase:

| Call         | Reads as                    |
| ------------ | --------------------------- |
| `holds x`    | x has been proven true      |
| `naf x`      | x has not been proven true  |
| `presumed x` | x has not been proven false |

The `in breach` rule in the example, rendered with `l4 render --format text`, reads:

```text
1. In breach if [filed on time] has not been proven true.
```

The square brackets mark an input of the rule, a blank for the reader to fill in (see [How it reads](../syntax/nlg.md#how-it-reads)).
