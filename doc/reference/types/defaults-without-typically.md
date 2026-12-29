# Defaults without `TYPICALLY`

**`TYPICALLY` and `WITHAL` have been removed.**
A file that uses either does not check: the checker reports an error for each use, `check/typically-removed` or `check/withal-removed`, and the error ends with the address of this page.
The words are still read, so that an old file gets that explanation and not a parse error.

You are here because you want a rule to carry a usual value, such as "unless the lease says otherwise, the grace period is 5 days" or "the standard paint job has two coats", and you want to know what to write.
Perhaps you found `TYPICALLY` in an older file or on an older page, or the checker sent you here.
This page says what to write instead, shows each recipe on a file you can run, and says plainly which uses of `TYPICALLY` have no replacement.

Meng ruled on 2026-12-26 that `TYPICALLY` and `WITHAL` are removed.
`WITHAL` builds a record from the usual values that `TYPICALLY` gives its fields, so it goes with `TYPICALLY`.
The record of the earlier decision, of 2026-12-10, is at the head of `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md`.
It says that what must be replaced is the author's ability to give an input a usual value, not the way `TYPICALLY` behaved.
The pages [`TYPICALLY`](TYPICALLY.md) and [`WITHAL`](WITHAL.md) now say only that the two words are removed.
Where this page describes the behaviour of a file that used them, it describes what that file did before the removal, and it is kept because it shows what changes when you move to a recipe.

## What to write instead

Decided by Claude 2026-12-26, pending Meng's review: which recipe replaces which use of `TYPICALLY`.
The record of the decision names `BUT WITH` (recipe 2) as the first alternative and does not choose the others.

| You want                                                           | Write                                                            | Recipe                                                |
| ------------------------------------------------------------------ | ---------------------------------------------------------------- | ----------------------------------------------------- |
| an input that a caller may leave out, with a usual value           | a `MAYBE` input, and a fallback in the rule                      | [1](#1-an-input-that-a-caller-may-leave-out)          |
| the same, where the usual value depends on another input           | the same, with the other input in the fallback                   | [1](#a-usual-value-that-depends-on-another-input)     |
| a record whose fields have usual values                            | a named standard value, and `BUT WITH` for the case that differs | [2](#2-a-record-whose-fields-have-usual-values)       |
| a record whose field a caller may leave out                        | a `MAYBE` field, and a fallback in the rule                      | [2](#when-a-caller-may-leave-a-field-of-a-record-out) |
| a fixed value that nobody overrides                                | a plain definition                                               | [3](#3-a-fixed-value-that-nobody-overrides)           |
| a usual value on a section `GIVEN`                                 | a plain definition, or an input of each rule that needs it       | [3](#a-usual-value-on-a-section-given)                |
| a usual value on a field of a choice that carries facts            | write every field wherever the choice is built                   | [4](#4-a-field-of-a-choice-that-carries-facts)        |
| an `ASSUME` with a `TYPICALLY`                                     | delete the `TYPICALLY`; move the `ASSUME` to a section `GIVEN`   | [5](#5-an-assume-with-a-typically)                    |
| a usual value on the input of a function written `GIVEN ... YIELD` | delete the `TYPICALLY`                                           | [6](#6-an-input-of-a-function-written-given--yield)   |

## 1. An input that a caller may leave out

A **`MAYBE`** input is one that holds either a value (`JUST 10`) or nothing (`NOTHING`); see [Types](README.md#lists-optional-values-and-choices).
Make the input a `MAYBE`, and write in the rule what to use when there is nothing.
Here a lease may state its own grace period for the rent, and when it states none the usual 5 days apply.
The usual value is written once, as a named definition, where a reader looking for "what happens when nothing was given" will find it.
The rule says in place which of the two to use: `CONSIDER` takes the value when there is one (`WHEN JUST days`) and the usual value when there is none (`WHEN NOTHING`).

```l4
GIVETH A NUMBER
`the usual grace period` MEANS 5

@export Is the rent late? Leave out the lease's grace period and the usual 5 days apply.
GIVEN `days since the rent was due` IS A NUMBER
      `grace period in the lease` IS A MAYBE NUMBER
GIVETH A BOOLEAN
`the rent is late` MEANS
  `days since the rent was due` GREATER THAN
    (CONSIDER `grace period in the lease`
       WHEN NOTHING THEN `the usual grace period`
       WHEN JUST days THEN days)
```

The whole file, with its checks: [defaults-without-typically-maybe.l4](defaults-without-typically-maybe.l4).
The older way to say the same thing was to write `` `grace period in the lease` IS A NUMBER TYPICALLY 5 `` and nothing else.

Write this shape, with the `GIVETH` line on the usual value and the `CONSIDER` in the rule itself.
It is the shape that `l4 export dmn`, `l4 export docassemble` and `l4 export catala` accept (see [what has no replacement yet](#what-has-no-replacement-yet)).
Do not move the fallback into a small rule of its own that takes an input as its argument, as in ``GIVEN stated IS A MAYBE NUMBER ... `grace period of` stated MEANS ...``.
It runs the same in L4, but `l4 export dmn` discards the argument of such a helper, with an advisory note only (`D-PARAM-AS-INPUT`).
The DMN model then reads an input named `stated` that no caller supplies, and never reads `grace period in the lease`.
Any argument does this, not only the `MAYBE` input: an age helper `drinking age of` that took the citizenship gave the same note, and the decision read an input `country` that no caller supplies.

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
The same three cases against the older file written with `TYPICALLY 5` gave the same three answers and the same `presumed` lists.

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
  age AT LEAST
    (CONSIDER `age limit`
       WHEN NOTHING THEN (IF citizenship EQUALS American THEN 21 ELSE 18)
       WHEN JUST limit THEN limit)
```

The whole file, which also declares `Citizenship`, with its checks: [defaults-without-typically-age.l4](defaults-without-typically-age.l4).
The fallback is an `IF` and not a second `CONSIDER`: with a `CONSIDER` inside the `CONSIDER`, `l4 export dmn` wrote L4 text where the model's expression should be (`1 blocking`, `D-LITERALEXPR`).
The cost is that an `IF` gives every other country the `ELSE` value.
With a third `Citizenship` added, `Japanese`, the `IF` file still checked without a warning and a Japanese person of 19 with no limit given came back `true`, as if the limit were 18, where the `CONSIDER` form warned `lint/non-exhaustive-match`.
When you add a country, add it to this rule.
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
  Only a case sent to `l4 batch` or to the **decision service**, the program that publishes rules for applications and AI agents to call, treats a fact it leaves out as `NOTHING` (for `l4 batch`, see [Facts a case leaves out](../../tutorials/getting-started/l4-cli/batch.md#facts-a-case-leaves-out); for the service, see [its documentation](../../../jl4-service/README.md#missing-and-uncertain-inputs)).
  The older file accepted that `WITH` call, and its `#EVAL` printed `NOTE: grace period in the lease took its default 5`.

These change without an error, because the file still checks and still answers:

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
  `l4 batch --validate-only` still calls a top-level `{}` for the input a type mismatch, `expected NUMBER, got object`, although the run accepts it as `NOTHING`.
- **A misspelt name is no longer refused, but it is warned of.**
  A case with `"grace period in the leas"` leaves the input out, so it is `NOTHING` and listed under `presumed`, and the unknown name is ignored.
  `l4 batch` says so on standard error, once for the run: `Unknown field 'grace period in the leas' (did you mean 'grace period in the lease'?). A name that matches no input is ignored, ...`.
  The decision service lists the same sentence under `warnings` in its answer.
  With a `TYPICALLY` the same case was refused, `Unknown field ... (did you mean ...?)`, in case the name misspelt the fact that was left out.
  `--presumption hard` refuses it, naming the unknown name and the input it leaves out.
- **`presumed` no longer lists a usual value taken at a `WITH` call inside your rules.**
  Suppose a rule calls another rule by name and leaves out an input that has a `TYPICALLY`, as `scaled WITH base IS b` leaves out `rate`.
  `l4 batch` then listed `"presumed":["WITH scaled: rate"]`, an entry for a usual value that no case could have supplied.
  With a `MAYBE` input the call has to say `rate IS NOTHING`, and `presumed` is `[]` for the same answer.
  A `MAYBE` field of a record that the rules read from JSON text with `JSONDECODE` is different: it is still listed, `JSONDECODE Settings: limit`, as it is for a `TYPICALLY` field, under `soft` and under `hard`.
- **A redeploy treats the change differently.**
  [Version control for rules](../../tutorials/getting-started/version-control-for-rules.md) says that a redeploy stops the removal of an input, and only reports a changed default.
  It also says that a rate written inside a rule's body is not a default, so changing it is not reported.
  So moving a deployed input to recipe 3 removes it, which a redeploy stops, and a later change to the fallback goes unreported.
  Moving it to recipe 1 changes the input's type in L4, but the service's code publishes a `MAYBE` input as its inner type and not required, as it does an input with a usual value (`FunctionSchema.hs`), and reports a changed default only when both versions publish one (`Compatibility.hs`).
  Read from that code and not run on a service: the redeploy probably goes through with no message, and the published `default` disappears from the schema without a notice.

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

A case sent to `l4 batch` could also leave out a field that had a `TYPICALLY`.
For an exported rule with `p IS A Paint`, where `coats` had `TYPICALLY 2`, the case `{"p": {"colour": "red"}}` gave the usual 2 coats and listed `p.coats` under `presumed`.
After the move the case is refused, `Missing required field 'p.coats' in JSON object`, and the schema lists `coats` as `required`; `jl4-schema` showed `"default": 2` for it and left it out of `required`.
Nothing replaces that use of a field's usual value: a case must give every field, or the field is a `MAYBE` (below).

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
GIVETH A NUMBER
`days allowed` MEANS 14
```

The whole file: [defaults-without-typically-constant.l4](defaults-without-typically-constant.l4).
The older form was an input, `` `days allowed` IS A NUMBER TYPICALLY 14 ``.

### What to watch for

- **No case and no `WITH` can change it any more.**
  ``... WITH `days allowed` IS 20`` is refused: ``I could not find a definition for the identifier `days allowed` ``.
  If a case may need another value, you want recipe 1, not this one.
- **Take the input out of everything that names it.**
  Out of the `GIVEN`, out of the rule's head if the head names it (`scaled rate x MEANS ...` becomes `scaled x MEANS ...`), and out of every call, by position or with `WITH`.
  With only the `GIVEN` line gone, the call `scaled 5 2` is refused, `check/wrong-argument-count`.
- **A case that still sends the input is ignored, with a warning.**
  Take `days allowed` as an input with `TYPICALLY 14`, and a rule that asks whether 15 days is more than it.
  The case with `"days allowed": 20` gave `false`; after the move it gives `true`, because the 14 now belongs to the rule.
  A case that sends `null` for it, or misspells its name (`"days alowed": 20`), was refused, and now gets `true` too.
  The answer carries no diagnostic, but `l4 batch` prints `Unknown field 'days allowed'. A name that matches no input is ignored, ...` on standard error, once for the run, and the decision service lists it under `warnings`.
  Under `--presumption hard` the case that sends the name is now refused, because the rule has no input of that name.
  Under `--presumption hard`, the case that leaves it out was refused (`Missing required field 'days allowed' in JSON object`), and is now answered.
  `presumed` no longer lists it, as the last bullet says.
- **Keep the `GIVETH` line, and expect OpenFisca to refuse the rule.**
  Without `GIVETH A NUMBER`, `l4 export catala` refuses the file: ``helper `days allowed` has no GIVETH; a Catala toplevel declaration needs its result type stated``.
  With it, `l4 export dmn`, `docassemble`, `catala` and `blawx` all exit 0.
  `l4 export openfisca` refuses a rule that reads a named constant, with or without the line: ``unbound reference `days allowed` (recursion, prelude values, and local bindings are not supported)``.
  The same rule written with `` `days allowed` IS A NUMBER TYPICALLY 14 `` exported to all five.
- **The answer no longer says it rests on the 14.**
  For the older file, a case that left `days allowed` out came back with `"presumed":["days allowed"]`; for this file, `"presumed":[]`, and `days allowed` is no longer in the published schema.
  The answer is the same.

### A usual value on a section `GIVEN`

A section `GIVEN` is a `GIVEN` indented under a `§` heading, which declares a fact once for every rule in the section; see [The section `GIVEN`](../syntax/section-given.md).
It used to take a `TYPICALLY`, which a call could override with `WITH`.
A heading can no longer give a value that a call may override.
There are two things to write instead:

- **A plain definition**, `` `the rate` MEANS 3 ``, as in the recipe above, which no call can override.
- **An input of each rule that needs it.**
  Declare it in that rule's `GIVEN` (a rule written with `DECIDE` also names it in its head), and pass it at each call.
  To let a caller leave it out, make it a `MAYBE` as in recipe 1.

What each of the two does to a call that wrote `WITH` on the section's value is under [What has no replacement](#what-has-no-replacement-yet).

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
The decision service refuses it too.
What does change is the schema, which lists the field as `required` once the `TYPICALLY` is gone: for `radius` with `TYPICALLY 1`, `jl4-schema` writes `"radius": {"default": 1, "type": "number"}` and does not require it, and without the `TYPICALLY` it writes `"radius": {"type": "number"}` and requires it.

## 5. An `ASSUME` with a `TYPICALLY`

On an `ASSUME`, a `TYPICALLY` was checked and recorded, but no run of the rules ever took it as the fact's value, and a case that left the fact out was refused, `Missing required field 'monthly rate' in JSON object`.
So the checker's error for it says to delete the clause, and no answer changes.
Then do what [`ASSUME`](ASSUME.md) says: move the `ASSUME` to a section `GIVEN` under the heading of the section whose rules read it, and write it without the `TYPICALLY`.
A run of the file, and a case sent to `l4 batch`, then do what they did before:

```l4
§ `Interest`
    GIVEN `monthly rate` IS A NUMBER
```

The whole file: [defaults-without-typically-assume.l4](defaults-without-typically-assume.l4).
The older file and this one gave the same two lines under `l4 batch --continue-on-error`: the case without the rate was refused, and the case that gave 2 gave 20.
An export read the old clause: `l4 export docassemble` of the older file wrote `default: 3` for the question, and of this one it wrote no default.

Do not carry the `TYPICALLY` across to the `GIVEN`.
The checker's warning for an `ASSUME` shows a `GIVEN` line that leaves the `TYPICALLY` off.
The script `etc/migrate-assume.mjs`, which [`ASSUME`](ASSUME.md) names, did not leave it off: run with `--write --add-heading` on a copy of the older file, it wrote ``GIVEN `monthly rate` IS A NUMBER TYPICALLY 3``.
Delete the clause from its output, or the checker reports an error for it.
If you want a usual value on that fact now, write it with recipe 1.

## 6. An input of a function written `GIVEN ... YIELD`

A function written inline accepted a `TYPICALLY` on its input and checked it, and no call could use it: a function is called by position, and a call by position gives every input.
So delete the `TYPICALLY`, and nothing else changes.
`doubler MEANS GIVEN n IS A NUMBER TYPICALLY 2 YIELD n TIMES 2` and the same line without `TYPICALLY 2` gave the same answers, `doubler 5` was 10 and `doubler 7` was 14, and `l4 run` exited 0 for both.

## What has no replacement yet

Some uses of `TYPICALLY` have nothing to take their place.
They are not softened here.
`TYPICALLY` has been removed, so no spelling of L4 says any of them now; if your file depends on one, it needs one of the recipes above and loses what is listed here.

- **The usual value shown to a client in the published schema.**
  `"default": 5` is how a client, a form or an AI agent learns what a rule will use.
  A `MAYBE` input is optional in the schema but shows no value.
- **A usual value on a section `GIVEN` that a `WITH` can override.**
  A section `GIVEN` written with a `TYPICALLY` took it when nothing was supplied, and ``doubled WITH `the rate` IS 5`` overrode it.
  A plain definition, `` `the rate` MEANS 3 ``, cannot be overridden: ``doubled WITH `the rate` IS 5`` is refused, `You are giving named inputs to doubled ... but it is not a function`.
  A section `GIVEN` with no usual value is a fact nobody has supplied: `#EVAL doubled` stops, ``I could not continue evaluating, because I needed to know the value of `the rate` but it is an assumed term``.
  A section `GIVEN` that is a `MAYBE` does give `NOTHING` to a case sent to `l4 batch` that leaves it out, and the line lists it under `presumed`.
  In a file, `#EVAL doubled` still stops, and the call has to say ``doubled WITH `the rate` IS NOTHING``.
  So does an `#ASSERT`, and so does any rule that reads the input through another rule: with `quad` calling `doubled`, `#ASSERT doubled EQUALS 6` and `#ASSERT quad EQUALS 12` were satisfied with the `TYPICALLY` and are "could not be evaluated" with the `MAYBE`, and `l4 run` exits 1 where it exited 0.
  Writing ``WITH `the rate` IS NOTHING`` in each makes both answer again.
  The tools that work out a contract outside a run stop the same way.
  Take a deadline `` WITHIN `the refund period` `` where the section `GIVEN` is `` `the refund period` IS A NUMBER TYPICALLY 14 ``: `l4 explore --contract "the refund duty"` explored 3 states and 4 transitions, exit 0.
  With the section `GIVEN` a `MAYBE` and the deadline written as a `CONSIDER` on it (`WHEN NOTHING THEN 14`), it explored 1 state and 0 transitions, exit 2, listing the act and the deadline as untried because the `GIVEN` is an assumed term.
  With a plain definition, `` `the refund period` MEANS 14 ``, it explored the same 3 states and 4 transitions, exit 0, but a `WITH` cannot override the 14.
  [`l4 lts`](../regulative/lts-list.md) stops the same way: with ``#TRACE `the refund duty` AT 0 WITH`` and the `TYPICALLY` form it printed `Seller MUST refund — due by 14` and `Next deadline: 14`, and with the `MAYBE` form it listed the deadline under "What could not be tried" and printed `Next deadline: not known here`.
  The position the [instance ledger](../regulative/ledger.md) serves already holds such a `GIVEN` open, with a usual value or without one, so it does not change (as that page describes; not run for this page).
- **The notes and defaults the exports write.**
  `l4 export catala` turned an input with a usual value into a Catala `context` variable with a default, `l4 export docassemble` pre-filled the question (`DA-TYPICALLY`), `l4 export openfisca` wrote a `default_value`, and `l4 export dmn` and `l4 export blawx` said in their fidelity reports that the usual value was dropped (`D-TYPICALLY`, `R-TYPICALLY`).
  A file written with a `MAYBE` input gets none of these: no `context` default, no pre-fill, no `default_value`, and no `TYPICALLY` note.
  What each export does with the `MAYBE` shape of recipe 1, run on the example files `-maybe.l4`, `-age.l4` and `-field.l4`:

  - `l4 export dmn` exits 0 and writes the fallback into the decision, `days_since_the_rent_was_due > (if grace_period_in_the_lease != null then grace_period_in_the_lease else the_usual_grace_period)`, with a `lossy` note, `D-MAYBE-NULL`: DMN has one `null`, so `NOTHING` and "could not be computed" can no longer be told apart.
  - `l4 export docassemble` exits 0 (an advisory note about floating-point numbers only), and asks a paired "is there an answer?" question for the input.
  - `l4 export catala` exits 0, with the input as `optional of decimal`.
  - `l4 export openfisca` exits 1 on all three: ``CONSIDER: `NOTHING` is not a constructor of an enum declared in this module`` for the first two, and for the record input of `-field.l4`, ``field `grace period` of `Lease` has type MAYBE OF NUMBER, which the OpenFisca export cannot represent as an input variable``.
  - `l4 export blawx` exits 1 on all three: `MAYBE beyond isJust/isNothing/fromMaybe: a MAYBE-valued parameter or result is outside the M1 fragment` for the first two, `CONSIDER with a binding pattern` for `-field.l4`.
  - `l4 export dmn-md` exits 0 but reports 2 or 3 blocking notes on these files (the `TYPICALLY` form of the rent rule gives 2), because it has no form for the expression; it is not a target for this shape.

  OpenFisca and Blawx refused every `MAYBE` form tried: the helper rule, an inline `CONSIDER`, and the prelude's `fromMaybe`.
  The same rent rule written with `TYPICALLY 5` exported to both.

- **The question order a yes-or-no default gives a wizard.**
  The planner that orders the questions of the ladder and of the interview drawn from a rule took a yes-or-no input on a rule's own `GIVEN`, or a yes-or-no `ASSUME`, that had a `TYPICALLY` as likely to have its usual value, which could change the order of the questions; see [Query planning](../query-planning/README.md#what-it-asks-first).
  A default on a record field did not reach it.
  A `MAYBE` input gives it no such hint.
- **The note that names the value used.**
  `#EVAL` printed `NOTE: grace period in the lease took its default 5` for a usual value taken, and a trace said so too.
  With a `MAYBE` input, `#EVAL` prints no `NOTE:` line, and `presumed` names only the input, for a case sent to `l4 batch` (and, as [the service documentation](../../../jl4-service/README.md#missing-and-uncertain-inputs) describes, to the decision service).
  An `#EVALTRACE` does show the value the fallback used: for the rent rule the trace has the lines `` `the usual grace period` `` and `5`.
  What no line says any more is that the value is a usual one.
- **Leaving an input out of a call in a file.**
  A call that named its inputs with `WITH` could leave out an input that had a usual value.
  With a `MAYBE` input the call has to say `NOTHING` (recipe 1).

## What does not change

- **`presumed`.**
  An answer from `l4 batch` or the decision service still lists the facts a case left out that the answer used, and a `MAYBE` input that a case left out is listed there already (recipe 1).
  What goes is the `WITH` entry, for a usual value taken at a call inside the rules, `WITH scaled: rate` (see recipe 1); a `JSONDECODE` entry stays.
- **`--presumption soft` and `--presumption hard`**, and the `presumption` field of a request to the decision service, as [the service documentation](../../../jl4-service/README.md#missing-and-uncertain-inputs) describes it for the service.
  `soft` is the default.
  `hard` refuses a case that leaves a fact out and names it, a `MAYBE` input included (recipe 1).
  At `l4 batch`, it does not refuse `null` or `{}` for a `MAYBE` input (see recipe 1).
- **A left-out `MAYBE` is `NOTHING`**, at `l4 batch` and at the decision service, as [Facts a case leaves out](../../tutorials/getting-started/l4-cli/batch.md#facts-a-case-leaves-out) and [the service documentation](../../../jl4-service/README.md#missing-and-uncertain-inputs) describe.
  That was never a `TYPICALLY`.

## See also

- [`TYPICALLY`](TYPICALLY.md) and [`WITHAL`](WITHAL.md): the two removed words, and the code of the error each draws
- [`BUT WITH`](record-update.md): a copy of a record with some fields changed
- [Types](README.md#lists-optional-values-and-choices): `MAYBE`
- [`ASSUME` (deprecated)](ASSUME.md): the older spelling of an input, and where each of its jobs goes now
- [`l4 batch`: facts a case leaves out](../../tutorials/getting-started/l4-cli/batch.md#facts-a-case-leaves-out)
