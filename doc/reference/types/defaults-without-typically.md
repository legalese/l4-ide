# Defaults without `TYPICALLY`

**`TYPICALLY` and `WITHAL` are deprecated, to be removed.**
Files that use them keep working: they still check and run as before.
No date and no release has been set for the removal.

You are here because you want a rule to carry a usual value, such as "unless the lease says otherwise, the grace period is 5 days" or "the standard paint job has two coats", and you want to know what to write today.
Perhaps you found `TYPICALLY` in an older file or on an older page.
This page says what to write instead, shows each recipe on a file you can run, and says plainly which uses of `TYPICALLY` have no replacement yet.

Meng ruled on 2026-12-10 that `TYPICALLY` is to be removed from `unstable`, and called it a deprecation on 2026-12-11.
`WITHAL` builds a record from the usual values that `TYPICALLY` gives its fields, so it goes with `TYPICALLY`.
The ruling is recorded at the head of `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md`.
It says that what must be replaced is the author's ability to give an input a usual value, not the way `TYPICALLY` behaves.
The pages [`TYPICALLY`](TYPICALLY.md) and [`WITHAL`](WITHAL.md) still describe how the two behave today, for a reader who has a file that uses them.

## What to write instead

Decided by Claude 2026-12-26, pending Meng's review: which recipe replaces which use of `TYPICALLY`.
The ruling names `BUT WITH` (recipe 2) as the first alternative and does not choose the others.

| You want                                                 | Write                                                            | Recipe                                                |
| -------------------------------------------------------- | ---------------------------------------------------------------- | ----------------------------------------------------- |
| an input that a caller may leave out, with a usual value | a `MAYBE` input, and a fallback in the rule                      | [1](#1-an-input-that-a-caller-may-leave-out)          |
| the same, where the usual value depends on another input | the same, with the other input in the fallback                   | [1](#a-usual-value-that-depends-on-another-input)     |
| a record whose fields have usual values                  | a named standard value, and `BUT WITH` for the case that differs | [2](#2-a-record-whose-fields-have-usual-values)       |
| a record whose field a caller may leave out              | a `MAYBE` field, and a fallback in the rule                      | [2](#when-a-caller-may-leave-a-field-of-a-record-out) |
| a fixed value that nobody overrides                      | a plain definition                                               | [3](#3-a-fixed-value-that-nobody-overrides)           |
| a usual value on a field of a choice that carries facts  | write every field wherever the choice is built                   | [4](#4-a-field-of-a-choice-that-carries-facts)        |
| an `ASSUME` with a `TYPICALLY`                           | move the `ASSUME` first, and drop the `TYPICALLY`                | [5](#5-an-assume-with-a-typically)                    |

## 1. An input that a caller may leave out

A **`MAYBE`** input is one that holds either a value (`JUST 10`) or nothing (`NOTHING`); see [Types](README.md#lists-optional-values-and-choices).
Make the input a `MAYBE`, and write in the rule what to use when there is nothing.
Here a lease may state its own grace period for the rent, and when it states none the usual 5 days apply.
The usual value is written once, in the small rule `grace period of`, where a reader looking for "what happens when nothing was given" will find it.

```l4
GIVEN stated IS A MAYBE NUMBER
GIVETH A NUMBER
`grace period of` stated MEANS
  CONSIDER stated
    WHEN NOTHING THEN 5
    WHEN JUST days THEN days

@export Is the rent late? Leave out the lease's grace period and the usual 5 days apply.
GIVEN `days since the rent was due` IS A NUMBER
      `grace period in the lease` IS A MAYBE NUMBER
GIVETH A BOOLEAN
`the rent is late` MEANS
  `days since the rent was due` GREATER THAN `grace period of` `grace period in the lease`
```

The whole file, with its checks: [defaults-without-typically-maybe.l4](defaults-without-typically-maybe.l4).
The older way to say the same thing was to write `` `grace period in the lease` IS A NUMBER TYPICALLY 5 `` and no helper.

### What to expect

Save these three cases as `rent-cases.json`, a file in JavaScript Object Notation (JSON), the plain-text format in which a case's facts are written.
The first leaves the grace period out, the second states 10 days, and the third leaves it out again.

```json
[
  { "days since the rent was due": 7 },
  { "days since the rent was due": 7, "grace period in the lease": 10 },
  { "days since the rent was due": 3 }
]
```

```
$ l4 batch defaults-without-typically-maybe.l4 --inputs rent-cases.json
{"diagnostics":[],"input":{"days since the rent was due":7},"output":[{"result":true,"trace":null}],"presumed":["grace period in the lease"],"status":"success"}
{"diagnostics":[],"input":{"days since the rent was due":7,"grace period in the lease":10},"output":[{"result":false,"trace":null}],"presumed":[],"status":"success"}
{"diagnostics":[],"input":{"days since the rent was due":3},"output":[{"result":false,"trace":null}],"presumed":["grace period in the lease"],"status":"success"}
```

A fact that a case leaves out is `NOTHING`, the rule falls back to 5, and the line says so under **`presumed`**: the answer rests on a fact nobody gave.
The second case gave the fact, so nothing was presumed.
The same three cases against the older file written with `TYPICALLY 5` give the same three answers and the same `presumed` lists.

`--presumption hard` withdraws the presumption.
A case that leaves the fact out is then refused, and the line names it:

```
$ l4 batch defaults-without-typically-maybe.l4 --inputs rent-cases.json --presumption hard --continue-on-error
```

The first and third cases come back with `"status":"error"` and the message `Missing required field 'grace period in the lease' in JSON object (a MAYBE left out is NOTHING only while presumption is soft)`.
The older file refused the same two cases, in other words: `it has a TYPICALLY default, but presumption is hard, so the default is not used`.

### A usual value that depends on another input

`TYPICALLY` could hold only one fixed value.
Given a usual value that is worked out, it refused the file: ``The TYPICALLY value for `age limit` must be a literal: a number, a string, or a nullary constructor such as TRUE, FALSE or NOTHING.``
A fallback in the rule is worked out where the input is read, so it can read the other inputs.

The legal drinking age depends on the person's country.
A venue may state a house limit of its own; when it states none, the limit of the person's country applies:

```l4
@export May this person drink? Leave out the age limit and the limit of the person's country applies.
GIVEN citizenship IS A Citizenship
      age IS A NUMBER
      `age limit` IS A MAYBE NUMBER
GIVETH A BOOLEAN
`may drink` MEANS
  age AT LEAST (CONSIDER `age limit`
                  WHEN NOTHING THEN `drinking age of` citizenship
                  WHEN JUST limit THEN limit)
```

The whole file, with the rule `drinking age of` and its checks: [defaults-without-typically-age.l4](defaults-without-typically-age.l4).
Three cases, with the answers they gave when run:

| Case                                        | Answer  | `presumed`  |
| ------------------------------------------- | ------- | ----------- |
| an American of 19, no limit given           | `false` | `age limit` |
| a Singaporean of 19, no limit given         | `true`  | `age limit` |
| an American of 19, with a limit of 18 given | `true`  | nothing     |

### What to watch for

Two things change loudly: L4 refuses the old call, and says what to change.

- **A call that gives its inputs by position must now write `JUST` or `NOTHING`.**
  `` `the rent is late` 7 10 `` is refused: ``The second input of function `the rent is late` ... is expected to be of type MAYBE OF NUMBER but is here of type NUMBER``.
  Write `` `the rent is late` 7 (JUST 10) `` or `` `the rent is late` 7 NOTHING ``.
- **A call in a file that names its inputs with `WITH` can no longer leave the input out.**
  `` `the rent is late` WITH `days since the rent was due` IS 7 `` is refused: ``you have not supplied these inputs: `grace period in the lease` of type MAYBE OF NUMBER``.
  Say `NOTHING`.
  Only a case sent to `l4 batch` or to the **decision service**, the program that publishes rules for applications and AI agents to call, treats a fact it leaves out as `NOTHING`.
  The older file accepted that `WITH` call, and its `#EVAL` printed `NOTE: grace period in the lease took its default 5`.

Four things change silently, because the file still checks and still answers:

- **The published schema no longer carries the usual value.**
  The schema is the list of facts a rule asks for, with the kind of each and whether it is required; `jl4-schema` writes it in JSON Schema, a standard way of describing the shape of JSON, and the decision service publishes it (see [the OpenAPI page](../../tutorials/legalese-cloud/openapi-spec.md)).
  For the older file `jl4-schema` writes `"grace period in the lease": {"default": 5, "type": "number"}`, and for this file it writes `"anyOf": [{"type": "number"}, {"type": "null"}]`, with no value shown.
  Both leave the input out of `required`.
  A client, a form or an AI agent that read the value from the schema no longer finds it.
  This is one of the uses with [no replacement yet](#what-has-no-replacement-yet).
- **The kind of the input is now `MAYBE NUMBER` and not `NUMBER`.**
  Whatever reads the schema or the rule's type sees a `MAYBE`.
- **A case that says `null` or `{}` for the input now gets the fallback, and `presumed` does not list it.**
  In JSON, `null` means "not known".
  With a `TYPICALLY` the case was refused, `Field 'grace period in the lease' is null, which means the value is not known, and that never takes the TYPICALLY default`.
  With a `MAYBE` input, `null` is `NOTHING`: the rule falls back to 5, `presumed` is `[]`, and `--presumption hard` accepts the case.
  The answer rests on a usual value that nothing records.
- **A misspelt name is no longer refused.**
  A case with `"grace period in the leas"` leaves the input out, so it is `NOTHING` and listed under `presumed`, and the unknown name is ignored.
  With a `TYPICALLY` the same case was refused, `Unknown field ... (did you mean ...?)`, in case the name misspelt the fact that was left out.
  `--presumption hard` still refuses it, as a missing input.

## 2. A record whose fields have usual values

A **record** is a bundle of named facts: a paint order has a colour, a number of coats, and a flag for rush jobs.
Write the usual record once, give it a name, and copy it wherever one case differs.
`BUT WITH` makes the copy and changes only the fields it names; see [`BUT WITH`](record-update.md).

```l4
GIVETH A Paint
`stock paint` MEANS Paint WITH colour IS Red, coats IS 2, rush IS FALSE

-- A glossy job is the usual one with three coats.
GIVETH A Paint
`glossy paint` MEANS `stock paint` BUT WITH coats IS 3
```

The older way was to write each usual value on its field, `coats IS A NUMBER TYPICALLY 2`, and to build the whole usual record with `Paint WITHAL`.
The whole file, with its checks: [defaults-without-typically-record.l4](defaults-without-typically-record.l4).

### What to expect

``#EVAL `stock paint` `` gives `Paint OF Red, 2, FALSE` and ``#EVAL `glossy paint` `` gives `Paint OF Red, 3, FALSE`.
The older file, with `TYPICALLY` on each field, `Paint WITHAL` and `Paint WITH coats IS 3`, gives the same two values.
It also printed a `NOTE:` under each, naming each field that took its usual value (`NOTE: coats took its default 2`); the new file prints none.

`stock paint` is a value like any other.
A rule may take a `Paint` as an input, and a case that differs from the usual one is `` `stock paint` BUT WITH rush IS TRUE ``.

A construction that leaves a field out is now refused, and the message names each field left out:

```
In this use of
  Paint (defined at ...)
you have not supplied these inputs:
  colour of type Colour
  rush of type BOOLEAN
```

That is `Paint WITH coats IS 3` on a `Paint` that has no usual values.

### When a caller may leave a field of a record out

The recipe above is for you, the author, building a record in a file.
When a **caller** may leave a field of a record out of a case, make that field a `MAYBE` and use the fallback of recipe 1:

```l4
DECLARE Lease HAS
  rent           IS A NUMBER
  `grace period` IS A MAYBE NUMBER
```

The whole file: [defaults-without-typically-field.l4](defaults-without-typically-field.l4).
A case `{"days since the rent was due": 7, "lease": {"rent": 900}}` gives `true`, with `"presumed":["lease.grace period"]`.
A case that gives `"grace period": 10` inside the lease gives `false`, with nothing presumed.
With `--presumption hard` the first is refused, naming `lease.grace period`.

## 3. A fixed value that nobody overrides

When the "usual value" is simply the value, because no case ever gives another, it is a fact of the rules and not an input.
A plain definition states it once, under a name:

```l4
-- The tenant has 14 days to pay.
`days allowed` MEANS 14
```

The whole file: [defaults-without-typically-constant.l4](defaults-without-typically-constant.l4).
The older form was an input, `` `days allowed` IS A NUMBER TYPICALLY 14 ``.

### What to watch for

- **No case and no `WITH` can change it any more.**
  ``... WITH `days allowed` IS 20`` is refused: ``I could not find a definition for the identifier `days allowed` ``.
  If a case may need another value, you want recipe 1, not this one.
- **The answer no longer says it rests on the 14.**
  For the older file, a case that left `days allowed` out came back with `"presumed":["days allowed"]`; for this file, `"presumed":[]`, and `days allowed` is no longer in the published schema.
  The answer is the same.

## 4. A field of a choice that carries facts

A choice such as `Circle HAS radius IS A NUMBER` carries facts of its own.
It used to take a usual value on a field, `radius IS A NUMBER TYPICALLY 1`.
Write every field wherever the choice is built, by name or by position:

```l4
GIVETH A Shape
`the usual shape` MEANS Circle WITH radius IS 1
```

The whole file: [defaults-without-typically-enum.l4](defaults-without-typically-enum.l4).
A construction that leaves a field out is refused, naming it, as in recipe 2.
Nothing changes for a case sent to `l4 batch`: it always had to give every field of such a choice, and `{"s": {"Circle": {}}}` is refused with `Missing required field 's.Circle.radius' in JSON object` whether the file says `TYPICALLY 1` or not.
The decision service refuses it too, as [the `TYPICALLY` page](TYPICALLY.md#on-a-field-of-an-alternative-that-carries-data) describes.

## 5. An `ASSUME` with a `TYPICALLY`

On an `ASSUME`, a `TYPICALLY` was checked and recorded, but no run of the rules ever took it as the fact's value, and a case that left the fact out was refused, `Missing required field 'monthly rate' in JSON object`.
So the first thing to do is what [`ASSUME`](ASSUME.md) says: move the `ASSUME` to a section `GIVEN` under the heading of the section whose rules read it, and write it without the `TYPICALLY`.
A run of the file, and a case sent to `l4 batch`, then do what they did before:

```l4
§ `Interest`
    GIVEN `monthly rate` IS A NUMBER
```

The whole file: [defaults-without-typically-assume.l4](defaults-without-typically-assume.l4).
The older file and this one gave the same two lines under `l4 batch --continue-on-error`: the case without the rate was refused, and the case that gave 2 gave 20.
An export still read the old clause: `l4 export docassemble` of the older file wrote `default: 3` for the question, and of this one it writes no default.

Do not carry the `TYPICALLY` across to the `GIVEN`.
The checker's warning for an `ASSUME` that carries a `TYPICALLY` still shows a `GIVEN` line that carries it across, and says that this can change an answer.
If you want a usual value on that fact now, write it with recipe 1.

## What has no replacement yet

Some uses of `TYPICALLY` have nothing to take their place.
They are not softened here.
If your file depends on one of them, `TYPICALLY` is still the only way to say it.

- **The usual value shown to a client in the published schema.**
  `"default": 5` is how a client, a form or an AI agent learns what a rule will use.
  A `MAYBE` input is optional in the schema but shows no value.
- **A usual value on a section `GIVEN` that a `WITH` can still override.**
  A section `GIVEN` written with a `TYPICALLY` takes it when nothing is supplied, and ``doubled WITH `the rate` IS 5`` overrides it.
  A plain definition, `` `the rate` MEANS 3 ``, cannot be overridden: ``doubled WITH `the rate` IS 5`` is refused, `You are giving named inputs to doubled ... but it is not a function`.
  A section `GIVEN` with no usual value is a fact nobody has supplied: `#EVAL doubled` stops, ``I could not continue evaluating, because I needed to know the value of `the rate` but it is an assumed term``.
  A section `GIVEN` that is a `MAYBE` does give `NOTHING` to a case sent to `l4 batch` that leaves it out, and the line lists it under `presumed`.
  In a file, `#EVAL doubled` still stops, and the call has to say ``doubled WITH `the rate` IS NOTHING``.
- **The notes and defaults the exports write.**
  `l4 export catala` turns an input with a usual value into a Catala `context` variable with a default, `l4 export docassemble` pre-fills the question (`DA-TYPICALLY`), `l4 export openfisca` writes a `default_value`, and `l4 export dmn` and `l4 export blawx` say in their fidelity reports that the usual value is dropped (`D-TYPICALLY`, `R-TYPICALLY`).
  [Exports](../../exports/README.md#what-each-export-does-with-typically) says what each format does, BPMN included.
  A file written with a `MAYBE` input gets none of these: no `context` default, no pre-fill, no `default_value`, and no `TYPICALLY` note.
  Where the fallback travels at all, it travels as part of the rule's expression: `l4 export dmn-md` of a rule that reads a `MAYBE` printed `(if rate != null then rate else 3) * base`.
  Two of the exports also refuse such a file outright.
  `l4 export openfisca` refuses the rent rule of recipe 1, ``cannot compile the call to `grace period of`: it is not an @export decision, and the export does not inline helpers``, and `l4 export blawx` refuses it, `MAYBE beyond isJust/isNothing/fromMaybe: a MAYBE-valued parameter or result is outside the M1 fragment`.
  The same rule written with `TYPICALLY 5` exported to both.
  `l4 export dmn`, `l4 export docassemble` and `l4 export catala` accepted the file with the `MAYBE` input.
- **The question order a yes-or-no default gives a wizard.**
  The ladder and the interview drawn from a rule take a yes-or-no input that has a `TYPICALLY` as likely to have its usual value, which can change the order of the questions; see [Query planning](../query-planning/README.md#what-it-asks-first).
  A `MAYBE` input gives it no such hint.
- **The note that names the value used.**
  `#EVAL` prints `NOTE: grace period in the lease took its default 5` for a usual value taken, and a trace shows it too ([`TYPICALLY`](TYPICALLY.md#in-a-trace)).
  With a `MAYBE` input, `presumed` still lists the input's name for a case sent to `l4 batch` or to the decision service, but nothing prints the value the fallback used.
- **Leaving an input out of a call in a file.**
  A call that names its inputs with `WITH` could leave out an input that had a usual value.
  With a `MAYBE` input the call has to say `NOTHING` (recipe 1).

## What does not change

- **`presumed`.**
  An answer from `l4 batch` or the decision service still lists the facts a case left out that the answer used.
  A `MAYBE` input that a case left out is listed there already (recipe 1).
- **`--presumption soft` and `--presumption hard`**, and the `presumption` field of a request to the decision service.
  `soft` is the default.
  `hard` refuses a case that leaves a fact out and names it, a `MAYBE` input included (recipe 1).
- **A left-out `MAYBE` is `NOTHING`**, at `l4 batch` and at the decision service, as [the `TYPICALLY` page](TYPICALLY.md#at-the-boundary-l4-batch-and-the-decision-service) describes.
  That was never a `TYPICALLY`.

## See also

- [`TYPICALLY`](TYPICALLY.md) and [`WITHAL`](WITHAL.md): what the two do today, for a file that uses them
- [`BUT WITH`](record-update.md): a copy of a record with some fields changed
- [Types](README.md#lists-optional-values-and-choices): `MAYBE`
- [`ASSUME` (deprecated)](ASSUME.md): the older spelling of an input, and where each of its jobs goes now
- [`l4 batch`: facts a case leaves out](../../tutorials/getting-started/l4-cli.md#facts-a-case-leaves-out)
