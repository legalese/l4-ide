# REFUSE

An expression, at any type, that stops evaluation because the model declines to answer — and says
why.

## Syntax

```l4
REFUSE "message"
```

The message is a **string literal**. It is not an arbitrary expression: a refusal's reason is meant
to be readable without running the program.

**Example file:** [refuse-example.l4](refuse-example.l4)

## Why it exists

Some questions a model should not answer. The law being encoded stops somewhere — a commencement
date below which there is nothing to say, a relief whose eligibility turns on facts the encoding
does not model, a schedule that has not been written yet. The honest answer there is not a number.

Before `REFUSE`, authors reached for the nearest available device, and each one was wrong in a way
that mattered:

- **A default value** ("return 0 below commencement") is a silently wrong answer, and the caller
  cannot tell it from a real one.
- **`NOTHING`** can be handled: a `CONSIDER` downstream turns "we decline" into "use the default",
  which is exactly the laundering the refusal was meant to prevent.
- **`ASSUME`** (deprecated; in older files) says "this is an unknown FACT". So it becomes a required input: it appears in the
  export schema, and a caller of the Reg CF money decisions was asked to supply a value for
  _"no Regulation Crowdfunding figure exists before commencement on 2016-05-16"_. Nobody can supply
  that. It is not a fact.

`REFUSE` says the thing directly. Nothing downstream can turn it into an answer, and it appears in
no export schema, because it is not an input.

## The taxonomy of non-answers

A refusal is one of several ways a rule can decline to produce an ordinary value, and choosing the
right one is a modelling decision. (From `specs/todo/PROPS-REDTEAM-2026-09-03.md` §2.8.)

| the non-answer                           | the construct                         | who handles it                                   | catchable?      |
| ---------------------------------------- | ------------------------------------- | ------------------------------------------------ | --------------- |
| a value that may be absent               | `MAYBE`                               | the rule, by matching                            | yes, as a value |
| an expected failure with a reason        | `EITHER`                              | the rule or its caller                           | yes, as a value |
| a fact not yet known                     | a blank, written as a section `GIVEN` | the boundary asks for it                         | n/a             |
| the law does not apply / is not in force | a value or a gate                     | savings and transitional provisions can reach it | yes             |
| the model does not cover this            | `REFUSE`                              | the boundary only                                | **no**          |
| a breach                                 | `LEST`                                | the obligation's own branch                      | structured      |
| an overridden conclusion                 | `SUBJECT TO`                          | the overriding rule                              | structured      |

The fourth and fifth rows are close, and the difference is legal, not technical. "Not in force" is
_determinate_ and a savings or transitional provision can operate on it, so it wants a value or a
gate. "The model does not cover this" is a statement about the ENCODING, not about the law, and
nothing in the law can reach it.

## House style: one named definition per refusal

Write the refusal as its own definition, named for what is not covered, and let the arms that reach
it read as the source text does:

```l4
GIVETH A NUMBER
`this schedule is not encoded for years before 2000` MEANS
    REFUSE "this schedule is not encoded for years before 2000"

GIVEN y IS A NUMBER
GIVETH A NUMBER
`the fee in year` y MEANS
    IF y AT LEAST 2000
    THEN 100
    ELSE `this schedule is not encoded for years before 2000`
```

Keep the definition's `@ref` on it, so the refusal carries its provenance the way every other
provision does.

A refusal used at more than one type is declared polymorphic:

```l4
GIVEN a IS A TYPE
GIVETH AN a
`this rule has not been written yet` MEANS REFUSE "this rule has not been written yet"
```

A 0-ary definition without `GIVEN a IS A TYPE` is monomorphic — it takes the first type it is used
at — so declare the type variable whenever the refusal serves two rules of different types.

The prelude's `TBD` is exactly this, and is the placeholder to reach for while drafting:

```l4
GIVEN a IS A TYPE
GIVETH AN a
TBD MEANS REFUSE "TBD: this rule has not been written yet"
```

## Uncatchable

Nothing in the language observes a refusal or converts it into an answer: not a `CONSIDER` over a
refusing `MAYBE`, not a boolean connective, not a `LET`, not a `WHERE`. There is no catch
construct, and a refusal is caught only at the directive boundary — which reports it as its own
outcome rather than as a value.

That is what makes a refusal analysable: with no handler stack, "can this rule decline?" is
reachability over the call graph rather than a question about control flow.

### Order matters, and it is left to right

`AND` and `OR` are lazy, so which operand is forced first decides whether a refusal is reached:

```l4
#ASSERT NOT (FALSE AND `not modelled`)       -- answers FALSE; the refusal is never forced
#ASSERT REFUSED (`not modelled` AND FALSE)   -- refuses
```

This is documented, not fixed. It means L4's connectives are not commutative in the presence of a
refusal, and it diverges from FEEL's commutative three-valued logic. The regulative connectives
`RAND` / `ROR` force NEITHER side eagerly, so they commit to no demand order at all.

## Testing a refusal

```l4
#ASSERT REFUSED e                        -- e must refuse
#ASSERT REFUSED e BECAUSE "message"      -- ...and the reason must be exactly this
```

The `BECAUSE` payload is a **string literal**, like `REFUSE`'s own message. The comparison is
made without evaluating it, so a computed payload does not parse rather than quietly constraining
nothing.

A plain `#ASSERT` has four outcomes, not two:

| what happened                      | what is printed                                                 |
| ---------------------------------- | --------------------------------------------------------------- |
| the expression is `TRUE`           | `assertion satisfied`                                           |
| the expression is `FALSE`          | `assertion failed`                                              |
| the expression REFUSED             | `assertion refused:` followed by `The model refuses to answer:` |
| the expression raised, or is stuck | `assertion could not be evaluated:` and the reason              |

`#ASSERT NOT e` where `e` refuses reports **refused**, not failed: `NOT` forces its operand, so the
refusal propagates through both polarities. That is the point — an assertion suite must be able to
tell a wrong answer from a declined one.

`#ASSERT REFUSED` fails, rather than holding, when the expression produces a value
(`assertion failed: expected a refusal, but the expression produced a value`) or refuses with a
different reason than `BECAUSE` named. An expression that RAISES is reported as an error, not as a
refusal — an error is not a refusal, and conflating them would destroy the distinction the
directive exists to test.

An `#ASSERT REFUSED` whose expression waits for a fact that nobody supplied, such as an `ASSUME`d `x` that nothing gives a value, is neither failed nor satisfied.
It reports `assertion could not be evaluated:` and names what it needs, as a plain `#ASSERT` of the same expression does, because the expression has produced no value and the assertion cannot say whether it would refuse.
An expression that is decided without the missing fact is judged as it always was: `#ASSERT REFUSED (x AND FALSE)` fails, because `x AND FALSE` is `FALSE` whatever `x` is.

When an `#ASSERT REFUSED` fails or could not be evaluated, `l4 run` exits with a non-zero code, as it does for any failed `#ASSERT`.

## What each surface prints

| surface               | a refusal shows up as                                                                                                                                                                                                             |
| --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `l4 run` (text)       | `The model refuses to answer:` and the reason. **Exit code 0** — a refusal is an answer, not a crash                                                                                                                              |
| `l4 run --json`       | a refusing `#EVAL` gets `"kind": "refused"` with `"reason"`; a refused `#ASSERT` keeps `"kind": "assertion"` with a null `"value"` and its reason under `"refused"`, **not** under `"error"`                                      |
| `l4 batch`            | the row's `"status"` is `"refused"` — a third terminal status beside `"success"` and `"error"` — and the batch does **not** stop on it                                                                                            |
| editor diagnostics    | a **Warning**, not an Error: a refusal is a designed outcome, and Error would squiggle every deliberate refusal in the corpus                                                                                                     |
| the decision service  | an answer: status `200`, body tagged `Refused`; a batch case's `@refused`; an MCP result with no `isError`. Never an interpreter error, which would read as a server fault                                                        |
| `l4/getDirectiveInfo` | `success` is **absent** (and `null` on the `L4.API` envelope), never `false`: a refusal is not a negative verdict                                                                                                                 |
| the REPL              | `Refused: ` and the reason                                                                                                                                                                                                        |
| an execution trace    | `↯ refused: <reason>` — a first-class event, distinct from a crash. Both renders say so: `l4 trace` text, and the `--format dot` node label                                                                                       |
| the export schema     | nothing. A refusal is not an input, so it is not a parameter                                                                                                                                                                      |
| the query plan        | no plan for a rule that may refuse, and one sentence that names each reason: `No query plan for eligible: it may refuse to answer, with the reason "the other conditions are not modelled".` A wizard asks nothing of such a rule |

The export schema row is what the corpus migration of 2026-09-06 made visible. Until then the encoding
floor in `jl4/examples/canon/us/regcf/cleanroom/` was an `ASSUME`, so it appeared in the exported JSON
schema as

```json
"no encoding of Part 227 exists for rule dates before 2022-09-20": { "type": "number" }
```

and in that function's `required` list — a caller of the money decisions was being asked to supply
the encoding floor. Written as a `REFUSE`, which it now is, it leaves the schema entirely; the
schema golden beside that file records the removal.

## How the decision service answers a refusal

The decision service answers a refusal with `200`, as it answers an answer, because declining is how the rules answer that case.
A `422` is only an evaluation that stops with an error.
The body is tagged `Refused`, and its `contents` is the refusal: its `tag` is `EvaluatorRefused`, its `contents` is the reason as the rule's author wrote it, and its `presumed` lists the defaults the refusal rests on, as an answer's does:

```json
{
  "contents": {
    "contents": "this schedule is not encoded for years before 2000",
    "presumed": [],
    "tag": "EvaluatorRefused"
  },
  "report": "default",
  "tag": "Refused"
}
```

Tell a refusal by its `tag`: an answer is tagged `SimpleResponse`, `TraceResponse` or `GraphVizResponse`, and its `contents` has a `result`.
An evaluation that stops with an error is tagged `Error`.

The service's other doors agree:

- A case of `/evaluation/batch` that refuses carries `@refused`, with the reason, in place of a `value`, and is counted in `casesProcessed`.
- An MCP tool call answers a refusal without `isError`, as it answers an answer, with that body as its text, so that an agent relays the refusal instead of treating the tool as broken.
  The text has each input's name in the tool's spelling, in the reason and in `presumed`: a reason that names the input `age in years` reaches the agent as `age-in-years`.
  A task, which a client that asks for one gets while the deployment is still compiling, ends with the same result.
- The WebMCP script for a web page reads the status and the tag the same way.
  Its tool result is an error for a status that is not `2xx` or a body tagged `Error`, so a refusal is a tool result with no error.
- The query plan is the one door that does not answer a refusal as an answer: it declines a rule that may refuse, as [the query plan](#the-query-plan-declines-a-rule-that-may-refuse) says.

The published OpenAPI document says so too: an evaluation's `200` is a `oneOf` of an answer and a refusal, with a discriminator on `tag`, so a client generated from the document knows that a `200` may carry a reason and no result.

The instance ledger is the exception.
An act whose guard reaches a `REFUSE` is not appended: the ledger answers `503`, with `"result": "unknown"`, `applied` false and `Retry-After: 1`, and the refusal's text in `because`.
See [the ledger's replies](../regulative/ledger.md#reading-a-reply).

## The query plan declines a rule that may refuse

A query plan names the inputs still needed to settle a rule's answer, so that a wizard can choose its next question.
A rule that may refuse has no query plan, whatever it answers and whatever inputs are already known: every planner declines it, and names each reason the rule may refuse with.
A plan would say which inputs settle an answer that the rule may not give.
For this rule:

```l4
GIVETH A BOOLEAN
`the other conditions are not modelled` MEANS
    REFUSE "the other conditions are not modelled"

GIVEN adult IS A BOOLEAN
GIVETH A BOOLEAN
eligible adult MEANS adult AND `the other conditions are not modelled`
```

the planner does not ask `adult`, and gives no list of questions at all.
It says why in one sentence:

```text
No query plan for eligible: it may refuse to answer, with the reason "the other conditions are not modelled".
```

A rule may refuse when a `REFUSE` is written in it, or in a rule it uses, directly or through others, in its own file or in one it imports, whether or not the inputs given reach that `REFUSE`.
A rule that refuses on only some paths, such as one ending `ELSE REFUSE "…"`, may refuse, and so does a rule that reaches the prelude's `TBD`, writes a date with `YMD` from the `daydate` library, or counts a deadline in `months` or `years` from the `periods` library.
With two reasons the sentence joins them with "or", and with three it writes them as "a", "b" or "c".
A decline claims nothing about any answer: it says that the rule may refuse, not that it does for any input.

Each place that plans says it in its own way:

- The decision service answers `/query-plan` with `400`, a body whose `"kind"` is `"declined"`, the `"rule"`, its `"reasons"`, and the sentence under `"error"`, also when the request carries an answer for every input.
  Only the plan is declined: the route that serves a rule's ladder diagram goes on drawing it.
  A rule beside it that cannot refuse is planned as usual.
  In the diagram a `REFUSE`, or the name of a rule without inputs that always refuses (`TBD` is one, and so is a rule that only says `TBD`), is a box that cannot be answered, and its reason is sent with it.
  Once the answers given lead evaluation to that box, the diagram gives no verdict.
  Some refusals are not shown that way, and the diagram can then give a verdict where L4 refuses:
  - a call with inputs of a rule that refuses, a comparison with a `REFUSE` inside it, and a rule or a `WHERE` definition that refuses on only some paths are boxes that can be answered;
  - a `CONSIDER` that takes a value apart and names what is in it (`WHEN JUST x`) is drawn as one box, which can be answered, and a `REFUSE` inside it is not seen;
  - a row of a `BRANCH`, an `IF` or a `CONSIDER` whose answer is `FALSE` has no branch of its own, and a `REFUSE` in its condition is drawn only where a later row has another answer.
- The editor's decision graph and the web editor draw the rule, give it no verdict, count no questions, and show `no answer`, with the sentence written under the bar.
  In the web editor the name of a rule from an imported file, `TBD` among them, looks like a box that can be answered.
- The REPL's `:queryplan` prints the sentence.

[The decision graph and the query plan](../functions/DECIDE.md#the-decision-graph-and-the-query-plan) says what else a plan can be refused for.

## Limits, as they stand today

Stated plainly, because you find these out anyway; the only question is whether you find out from
us or from a wrong answer.

- **The message must be a string literal.** `REFUSE 42` is a type error; `REFUSE (1 PLUS 1)` does
  not parse. Interpolated or computed reasons are not supported. The same holds for the `BECAUSE`
  payload of `#ASSERT REFUSED`: `BECAUSE 42` is a type error and `` BECAUSE `some string decision` ``
  does not parse. That is stricter than it needs to be for the grammar's sake, and deliberately so —
  the comparison is decided statically, so a payload the evaluator could not read would degrade into
  "this directive constrains nothing", i.e. an assertion satisfied by _any_ refusal reason.
- **`l4 verify` does not model a refusal; it marks a rule that may refuse.**
  The propositional verifier has no place for a refusal in the questions it draws, and reads a `REFUSE` as one more opaque leaf.
  So a rule that can only ever refuse or be false, such as `` `combo` y MEANS `eligible` y AND REFUSE "…" ``, has no finding.
  Without a mark, "no findings" would read as it does for a rule with nothing wrong with it.
  So `l4 verify` analyses the rule as it does any other and reports what it finds, and lists the rule as one that **may refuse**, with each reason it may refuse with.
  It never lists such a rule as clean: where it would say "no propositional findings" it says "no propositional findings where it answers".
  The JSON entry of the rule has `mayRefuse` and a `refusals` list, and `summary.mayRefuse` counts these rules.
  A rule may refuse when a `REFUSE` is written in it, in a local definition of it, or in a rule it calls, in the same file or an imported one.
  That is read off what is written, not worked out from the inputs, so a `REFUSE` on one path only, or one that no input reaches, still marks the rule.
  A rule that `l4 verify` does not analyse, such as one that does not return a boolean, is listed with the reason it was not, and is marked as well if it may refuse.
  By default a marked rule leaves the exit status alone, so a run that ends `0 finding(s)` with a marked rule in it has not shown that rule to be sound: read the marks as well as the exit status.
  `l4 verify --fail-on-may-refuse` makes a marked rule fail the run, analysed or not, with exit status 1, as a finding does.
  Removing a condition can change when a rule that may refuse refuses, so there the finding that a condition adds nothing holds "where the rule answers", and says so; so do the two findings that say what the rule evaluates to.
  **A rule that writes a date with `YMD` from the `daydate` library may refuse, even when the date is valid, as `YMD 2026 5 1` is.**
  `YMD` refuses a month or a day that does not exist, such as `YMD 2026 28 7`, and a year that is not a whole number, and `l4 verify` reads what is written, not what the inputs are, so any rule that reaches `YMD` may refuse.
  The reasons listed for it are then `YMD: that month has no such day in that year`, `YMD: the month is not a whole number from 1 to 12` and `YMD: the year is not a whole number`, beside a date that is plainly in range, and the rule is analysed all the same.
  **The prelude's `TBD` is the exception, by ruling R7**: `l4 verify` reports a rule's refusals per reason, with the prelude's `TBD` set apart and warned of separately, as the design asks of `Ref(f)`.
  A rule whose only refusal in reach is `TBD` is not marked, and is analysed with `TBD` as one more opaque leaf.
  Every decision that reaches `TBD`, whether it was analysed or not, gets a warning that it reaches a placeholder that refuses with `TBD: this rule has not been written yet`.
  The JSON entry of such a decision has a `placeholders` list, and `summary.placeholders` counts them.
  A rule with any other refusal in reach is marked, and the reasons listed for it do not include the reason of `TBD`.
  `TBD` is recognised by its name and by where it is defined, not by what it says, so a `TBD` of your own, or a `REFUSE` worded like it, is a refusal like any other.
  It is the prelude's only when `l4` reads the prelude built into it, or the one in the `jl4-core/libraries` directory of a checkout of the L4 source.
  A copy of the prelude that `l4` loads from another directory, such as one `JL4_LIBRARY_PATH` names, is not recognised, so its `TBD` counts as an ordinary refusal and the rule that reaches it is marked.
  Modelling a refusal in the analysis, so that a rule that may refuse could be checked for the inputs where it answers, is not built.
- **Order-dependence under lazy `AND` / `OR`**, as above, and no demand order at all under
  `RAND` / `ROR`.
- **A rule that may refuse has no question list, even for inputs that never reach the refusal.**
  The planner reads what is written, not what the inputs are, so a rule with a `REFUSE` on one path only, or in a definition that no input reaches, is declined, and so is a rule that writes `YMD 2026 5 1`.
  Planning such a rule for the inputs where it answers is not built.
- **`#ASSERT REFUSED e BECAUSE "…"` where `e` ends in a `BREACH`**: `BREACH` itself takes an
  optional `BECAUSE`, and it wins. Bracket the expression if you need the outer reading.
- **One backend carries a refusal; the rest refuse the module.** DMN has an image for it as of
  2026-09-05. No other backend emits a refusal at all, and none emits one as something a caller
  could be asked to supply.

  - **DMN** lowers a refusal to FEEL `null`, keeps the refusing row, and puts the author's reason
    on that row's `<description>` — or on the `<decision>`'s own, when the whole body refuses. Every
    decision that can refuse carries a `D-REFUSE` note naming the reason, `Lossy` when every caller
    can fence the null from an `IF`/`CONSIDER` arm and `Blocking` when one cannot. What DMN cannot
    carry is the DISTINCTION: FEEL has one `null` and spells "declined", "absent" and "could not be
    computed" with it, so no reader of the artifact alone can recover which was meant.
    [The DMN and BPMN page](../../exports/dmn-bpmn.md#when-a-decision-can-refuse) has the whole
    image, including the enum case where the two target engines disagreed.
  - **The dmnmd markdown carrier** (`export dmn-md`) cannot carry one. Its cell grammar is a number,
    an integer range, or a bare token, with no `null`, so a refusing table is **omitted**; a bare
    `null` cell would be read back as the string `"null"`. The markdown says so itself, with an
    `<!-- OMITTED: … -->` marker per dropped decision, and the fidelity report locates each one.
    The command still exits 0.
  - **Catala** and **docassemble** refuse the module, naming `REFUSE` (`DA-REFUSE`). The designed
    images (Catala emits no definition; docassemble shows a terminal screen carrying the reason)
    are not built.
  - **OpenFisca** and the **relational / Blawx** path refuse by name. On the relational path this
    matters more than elsewhere: its whole surface is propositional, so a refusal admitted as an
    atom would be something Prolog could assert or negate.
  - **MLIR / WASM** marks the export unsupported and does not run it (`jl4-mlir run` prints the
    reason and exits 1). Send the request to jl4-service, which raises the refusal properly.

  The full per-backend image is `specs/todo/PROPS-REDTEAM-2026-09-03.md` §6 item 6, as amended by
  `specs/todo/IMPLICIT-PROPS-DESIGN.md` §11.9.1 for DMN.

- **The refusal set `Ref(f)` is not built.** The design calls for every function to carry its
  reachable refusal reasons on hover and in the export schema, the way it already carries its
  read-set. It is not here yet.
- **`TBD` is distinguished from a hand-written refusal in `l4 verify` only.**
  `l4 verify` sets it apart by ruling R7 (the limit on `l4 verify` above).
  Where it is reported as a refusal, its reason begins `TBD:`.
  Warning separately on placeholders elsewhere needs `Ref(f)` first.
- **Most curated refusals in the corpus are now a `REFUSE`** (2026-09-06): the encoding floor in
  `jl4/examples/canon/us/regcf/cleanroom/`, the DMN exhibits `jl4/examples/dmn/gst-rate.l4` and
  `ymd-dates.l4`, and `jl4-core/libraries/daydate.l4`'s `YMD`. That last one
  deserves a note. An out-of-range `YMD 2026 28 7` is invalid _input_ rather than a case the law
  does not cover, and the principled fix would be a constructor that answers `EITHER` a reason
  or a date. That is a change to the library's interface, which every date in the corpus relies
  on; until it is made, `REFUSE` is the one construct that keeps the constructor loud without
  turning its sentinel into something a caller could supply.
- **The Reg CF corpus's own two refusals have NOT moved**, and the reason is a DMN limit this
  page did not know until it was measured (2026-09-06). `jl4/examples/canon/us/regcf/regcf.l4`'s
  commencement floor is read by five decisions the exporter emits as business knowledge models
  (`investment limit`, `financial statements required`, `offering is within the offering limit`,
  `investor is within the investment limit`, `the transaction qualifies for the section 4(a)(6)
exemption`). A decision that can refuse is not `DMN-SAFE`, and a BKM that is not safe is
  emitted as an ordinary parameterised decision instead — so with the floor spelled `REFUSE`, and
  nothing else changed, the corpus model goes from 10 BKMs to 5, from 70 decisions to 76, and
  from 29 inputs to 58, because each demoted decision now needs its own copy of `investor`,
  `offering` and the rest (`investor_2` … `investor_6`, reported as `D-SCOPE` and `D-RENAME`),
  with 31 Blocking `D-REFUSE` notes. The engine cases and three exporter tests are written
  against the BKM shape. Whether a refusing BKM should stay a BKM is an exporter design
  question, not a corpus one; until it is answered, the floor stays an `ASSUME` bottom — and so,
  since 2026-09-08, does the second refusal, "the COVID-19 temporary rules … are not modelled
  here". That one had been left as the section `GIVEN` the 2026-09-05 sweep turned it into, on
  the reasoning that it is "a suppliable input, which a refusal should never be" — correct
  reasoning, and it has now been acted on. The sweep's classifier keyed on the NAME
  (`etc/migrate-assume.mjs`, `REFUSAL_NAME`), which matched the commencement floor and missed
  this one; the refusal built for `IMPLICIT-PROPS-DESIGN.md` §11.19 found it, because a
  suppliable input in an imported module is exactly what that refuses. Both markers are now
  `ASSUME` bottoms, and both migrate to `REFUSE` together when the DMN image lands.
  `jl4/examples/dmn/refuse.l4` remains the worked example of the DMN image.

## Related

- **[ASSUME (deprecated)](../types/ASSUME.md)** — what the older keyword did, and where each of its jobs went
- **[IF](IF.md)** / **[CONSIDER](CONSIDER.md)** — the arms that reach a refusal
- **[Errors and Troubleshooting](../errors/README.md)**
