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

A function marked `@export` takes, as inputs, the `ASSUME`s that its own body reads from its own file.
The caller supplies them with the `GIVEN` inputs.

```l4
ASSUME `the applicant's age` IS A NUMBER
ASSUME `an unused fact` IS A BOOLEAN

@export Check whether the applicant is an adult
DECIDE `the applicant is an adult` IF `the applicant's age` >= 18
```

Here `` `the applicant's age` `` is an input of `` `the applicant is an adult` ``; `` `an unused fact` `` is not.

### When an ASSUME keeps a rule from deploying

In these cases `l4 check` warns at the `@export`, and the deploy leaves the rule out and deploys the file's other rules:

| The exported function...                          | Fix                                                                                    |
| ------------------------------------------------- | -------------------------------------------------------------------------------------- |
| reads an `ASSUME` that has no type written        | Write the type after `IS A`, as in ``ASSUME `the rate` IS A NUMBER``.                  |
| reaches an `ASSUME` only through another function | Pass the value in as a `GIVEN`, to the exported function and to each function between. |
| reads an `ASSUME` that an imported file declares  | Pass the value in as a `GIVEN`.                                                        |

A request gives its values to the body of the exported function, and not to the functions that it calls.
For an example, see [An @export that reaches an ASSUME it cannot be given](../errors/README.md#an-export-that-reaches-an-assume-it-cannot-be-given).

Some `ASSUME`s cannot be inputs at all, whether the exported function reads them itself or through another function:

| The `ASSUME`...                                                        | Fix                                 |
| ---------------------------------------------------------------------- | ----------------------------------- |
| is a function, or takes inputs of its own                              | Define it with `DECIDE` or `MEANS`. |
| is an `EVENT`, a `DEONTIC`, or a record with a function in a field     | Define it with `DECIDE` or `MEANS`. |
| has a type that is itself assumed                                      | Declare the type, as below.         |
| stands for a value of any type, as a placeholder for an unwritten rule | Define it with `REFUSE`, as below.  |

No value of a type that is itself assumed can be written, so it cannot be sent:

```l4
ASSUME Colour IS A TYPE
ASSUME `the colour of the car` IS A Colour
```

Declare the type instead, and `` `the colour of the car` `` becomes an input:

```l4
DECLARE Colour IS ONE OF red, green, blue
ASSUME `the colour of the car` IS A Colour
```

An `ASSUME` that stands for a value of any type is a placeholder, as the prelude's `TBD` once was:

```l4
GIVEN a IS A TYPE
GIVETH AN a
ASSUME `the rule still to be written`
```

Define it with `REFUSE` instead.
The rule then deploys, and answers wherever it does not reach the placeholder:

```l4
GIVEN a IS A TYPE
GIVETH AN a
`the rule still to be written` MEANS REFUSE "this rule has not been written yet"
```

### Function-typed inputs are not supported yet for `@export`

An exported function cannot take an input of function type yet, whether it is a `GIVEN` input or an `ASSUME` it uses.
An `ASSUME` that takes inputs of its own is a function too, as `` `the discount on` `` is here:

```l4
GIVEN `the price` IS A NUMBER
ASSUME `the discount on` `the price` IS A NUMBER
```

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
