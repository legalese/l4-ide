# ASSUME

`ASSUME` declares a name and its type without giving it a value or a definition.
Use it for facts that are supplied from outside, and for functions whose definition lives elsewhere.

## Syntax

```text
ASSUME name IS A Type
ASSUME name IS A FUNCTION FROM Type1 AND Type2 TO Type3
```

**Example file:** [assume-example.l4](assume-example.l4)

## Examples

```l4
ASSUME `the applicant's age` IS A NUMBER
ASSUME `the applicant is employed` IS A BOOLEAN
ASSUME `the tax on` IS A FUNCTION FROM NUMBER TO NUMBER

DECIDE `the applicant qualifies` IF
      `the applicant's age` >= 18
  AND `the applicant is employed`
```

An assumed name can be used anywhere its type fits, and the file type-checks.
Evaluating an expression that needs its value stops with "I could not continue evaluating, because I needed to know the value of … but it is an assumed term."
To try such a rule with values, give the facts as `GIVEN` inputs instead, or publish it with `@export` as below.
To check an `#ASSERT` about an assumed name for every value it could take, use `l4 prove`: see [Prove an assertion for every input](../../tutorials/getting-started/proving-assertions.md).

For a polymorphic assumed function, see [FOR ALL](for-all.md).

## ASSUME and `@export`

When a function marked `@export` reads a top-level `ASSUME` of its own file, the assumed name becomes an input of the exported function, and the caller supplies it with the `GIVEN` inputs.
This holds for an `ASSUME` whose type is written, after `IS A` or in a `GIVETH` above it, when a `GIVEN` of that type would be accepted.
An `ASSUME` written with neither has no type to send: the service lists it as a required input of no checked type, a request cannot give it a value that is used, and the rule stops with "I needed to know the value of … but it is an assumed term".
Write its type.
An `ASSUME` that is a function, or that takes inputs of its own, cannot be an input, and an `@export` that reads one is refused: see [Function-typed inputs are not supported yet for `@export`](#function-typed-inputs-are-not-supported-yet-for-export).
An `ASSUME` that no exported function reads stays as it is.

```l4
ASSUME `the applicant's age` IS A NUMBER
ASSUME `an unused fact` IS A BOOLEAN

@export Check whether the applicant is an adult
DECIDE `the applicant is an adult` IF `the applicant's age` >= 18
```

Here `` `the applicant's age` `` is an input of `` `the applicant is an adult` ``; `` `an unused fact` `` is not.

Only an `ASSUME` that the exported function reads itself, and that its own file declares, becomes an input.
A request gives the inputs to the body of the exported function, and not to the functions that it calls.
So an `ASSUME` that the exported function reaches only through another function has no value there.
Nor does an `ASSUME` that an imported file declares.
`l4 check` warns at the `@export` of such a rule.
The deploy leaves the rule out, with a warning.
See [An @export that reaches an ASSUME it cannot be given](../errors/README.md#an-export-that-reaches-an-assume-it-cannot-be-given).
The fix is to pass the value in as a `GIVEN`.
An `@export` refuses a `GIVEN` of some types too: a function, a record with a function in a field, an `EVENT`, a `DEONTIC` and a type that stands for any type.
For an `ASSUME` of one of the first four of those types, and for one that takes inputs of its own, the fix is to define it with a `DECIDE` or `MEANS` instead of assuming it.
For an `ASSUME` of an abstract type, one whose type mentions a type variable (`GIVEN a IS A TYPE`, `GIVETH a`, `ASSUME TBD1`) or a type that is itself assumed (`ASSUME Colour IS A TYPE`, `ASSUME c IS A Colour`), also a record with a field of one, no value of that type can be written: give it a type that can be sent, and then pass it in as a `GIVEN`.

### Function-typed inputs are not supported yet for `@export`

An exported function cannot take an input of function type yet, whether it is a `GIVEN` input or an `ASSUME` it uses.
An `ASSUME` that takes inputs of its own is a function too: one with a `GIVEN` of a value above it (`GIVEN x IS A NUMBER`, then `ASSUME f x IS A NUMBER`), whether its type comes after `IS A` or is in a `GIVETH` above it (`GIVEN x IS A NUMBER`, `GIVETH A NUMBER`, then `ASSUME h x`).
A `GIVEN` of a type, as in `GIVEN a IS A TYPE`, `GIVETH a`, `ASSUME TBD1`, is not an input of the `ASSUME`: it makes the `ASSUME` hold for any type.
Here is an `ASSUME` of function type:

```text
ASSUME `the test` IS A FUNCTION FROM NUMBER TO BOOLEAN
@export Apply the test
DECIDE `passes` IF `the test` 42
```

`l4 check` warns that the rule cannot be deployed, because its input `the test` is a function; the service deploys the file without that rule, and says that it left it out.
A function cannot be sent as JSON over REST or MCP, and an assumed function has no definition to run.
See [An @export with an input or result that cannot be sent yet](../errors/README.md#an-export-with-an-input-or-result-that-cannot-be-sent-yet).

## Related pages

- [GIVEN and GIVETH](../functions/GIVEN.md): inputs of a function
- [DECLARE](DECLARE.md): types and type expressions
- [Deploy your rules](../../tutorials/deploying-rules/exporting-rules-for-deployment.md): `@export` in practice
