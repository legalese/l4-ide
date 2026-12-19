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

## Unknowns through AND, OR and NOT

For a runnable demo, including a breach-versus-permission example and `kand` / `kor` / `knot`, which carry "unknown" through the connectives by truth-functional strong Kleene (#526 §4.1(a)), see [negation-as-failure-examples.l4](../../../jl4/examples/ok/negation-as-failure-examples.l4).

`kand`, `kor` and `knot` are a pattern you copy, not part of this library, and they will not be added to it: the evaluator itself is to carry an unknown input through `AND`, `OR` and `NOT` (#526).
A `NOTHING` that is data, a `MAYBE BOOLEAN` field or the result of a lookup, still needs `CONSIDER`, or one of the three functions above, to become a `BOOLEAN`.

## Relation to logic-programming output

The three values are exactly the proof-theoretic states of a logic program: provable, refutable (classical `-p`), and unproven (default negation `not p`).
That makes this library the designated landing zone when L4 is emitted to, or imported from, a logic-programming target.
`specs/proposals/LOGIC-PROGRAMMING-BACKENDS-SPEC.md` (swipl, ASP, PROLEG, Logical English) proposes erasing `holds` / `naf` / `presumed` into each target's native negation at the eliminator, and `specs/todo/BLAWX-EXPORT-SPEC.md` (Blawx, whose reasoner is s(CASP)) runs the same mapping in both directions: on import, `not p` lifts back as `naf`, `-p` as proven falsity, and Blawx's `#abducible` hypotheses as `NOTHING`-valued inputs.
For the Blawx side of that story, s(CASP)'s two negations, duals and abducibles taught from scratch, see [Blawx and s(CASP)](../../concepts/neighbours/blawx-and-scasp.md).

The library's source is [jl4-core/libraries/negation-as-failure.l4](https://github.com/legalese/l4-ide/blob/main/jl4-core/libraries/negation-as-failure.l4).
