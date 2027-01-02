# DMN and BPMN

## What DMN and BPMN are

**DMN** — Decision Model and Notation — and **BPMN** — Business Process Model and Notation — are
OMG standards, the same standards body behind UML. They are the lingua franca of enterprise
business-rules work, and between them they cover the two halves of "what does the organisation
do?"

**DMN describes decisions.** Its central artifact is the decision table: a grid, readable and
editable in a spreadsheet-like UI, where each row is a rule and each column an input or output.
Business analysts author and review these directly, without a developer in the loop. Decision
tables compose into a decision requirements diagram showing which decisions feed which, and the
expressions inside cells are written in FEEL, DMN's own expression language. Engines that execute
DMN include Camunda and KIE/Drools.

**BPMN describes processes.** Its artifact is the process diagram: tasks, gateways, events,
timers, and pools for the different parties. It answers "who does what, in what order, and what
happens if they miss the deadline?"

The two are designed to work together — a BPMN process reaches a decision point and delegates to a
DMN decision through a business rule task.

## Why compile L4 to it

This is the export for handing your rules to an organisation rather than an individual.

- **Business stakeholders can read it without learning anything.** A decision table is the format
  in which enterprise rules are already discussed. Putting your L4 into it means the review
  conversation happens in the reviewer's notation.
- **It runs on engines companies already own.** DMN is executed by commercial and open-source
  engines that are already deployed, monitored, and integrated. The export lands in that world
  rather than asking for a new runtime.
- **The regulative layer becomes a picture that is actually true.** BPMN is generated from L4's
  deontic rules — `PARTY p MUST a WITHIN d HENCE … LEST …` — by extracting the state graph. That
  layer genuinely _is_ a transition system, so drawing it as one asserts nothing the source did
  not. (Predicates are a different matter and deliberately stay out of the diagram; see
  [logic, not flowcharts](../concepts/language-design/logic-not-flowcharts.md).)
- **Deadlines and breach become first-class.** A plain `WITHIN` becomes a timer boundary event and
  a `LEST` becomes the path taken when it fires — which is exactly how a process modeller would
  have drawn it by hand. (An anchored `WITHIN` is carried as a condition instead; see below.)

## The command

```
l4 export dmn FILE
l4 export dmn-md FILE
l4 export bpmn FILE
```

Each notation is its own subcommand: `dmn` writes DMN 1.3 XML, `dmn-md` dmnmd markdown, and
`bpmn` BPMN 2.0 XML. Each one accepts only the flags it reads, and `l4 export dmn --help` lists
them.

| Flag                     | Effect                                                                              |
| ------------------------ | ----------------------------------------------------------------------------------- |
| `--output FILE`          | write the document to `FILE` instead of stdout                                      |
| `--fidelity-report`      | also emit the full fidelity report; a one-line tally prints either way              |
| `--fail-on SEVERITY`     | exit non-zero at `blocking`, `lossy` or `advisory`; default `none`                  |
| `--model-name NAME`      | `dmn`, `dmn-md`: the `<definitions>` name and namespace seed                        |
| `--flavor ENGINE`        | `dmn` only: `camunda` (default) or `kie`                                            |
| `--include-tests`        | `dmn`, `dmn-md`: also emit decisions that are test scaffolding — off by default     |
| `--rule NAME`            | `bpmn` only: which regulative rule to export; see below for when it may be left out |
| `--deadline-unit POLICY` | `bpmn` only: how to read a unitless `WITHIN` — `days` (default) or `refuse`         |

With no `--rule`, `l4 export bpmn` exports the root: the one rule that no other rule of the file hands over to, provided every other regulative rule of the file is drawn inside its process.
A rule that is handed over to is a step of the process of the rule that hands over to it, and is drawn inside it.
A `CONSIDER` whose arms continue the process is such a step.
The command refuses, and names the rules, when there is no root (rules that hand over to each other in a loop), when there are several (unrelated rules), and when the one root's process would leave another rule out (a rule beside a separate loop).
`--rule` then picks one.

A file whose rules hand over to each other in a loop has no root.
The commonest one is a `CONSIDER` that sends the process back to the rule that began it, with an arm such as ``WHEN `refer back` THEN `the review` ``.
It needs `--rule`: `l4 export bpmn review.l4 --rule 'the review'`.
Before a `CONSIDER` could be a rule of its own, such a file had one rule and exported without `--rule`; now it has two, and the command refuses rather than guess which of them is the process.

`--flavor` exists because the two major engines disagree on exactly one point: whether a
`<decisionService>` may be the target of a `<knowledgeRequirement>`. Camunda 8 rejects the entire
file at parse time if it is, so that shape is emitted only for `kie`. Choose the flavour matching
the engine you will actually run on.

If that engine is Camunda 8, read [two limits of it](#camunda-8-large-whole-numbers-and-times-in-two-zones) first: a whole number from 2^63 up, and one moment written in two time zones, can give a wrong answer there with no note in the report.

`dmn-md` is worth knowing about: it emits decision tables as markdown rather than XML, which is far
easier to read in a diff or a pull request than DMN's XML.

## What they consume

They take **different layers of L4**, which is why they are one command with two very different
outputs:

- **DMN** takes the decision layer — `@export`ed decisions, lowered to decision tables and the
  requirement graph between them.
- **BPMN** takes the **regulative** layer — the deontic rules, via their state graph. A file with
  no regulative rules has no BPMN to emit.

By default DMN's population filter omits decisions that are only test scaffolding, referenced from
directive arguments with no real callers. Emitting a fixture as a `<decision>` would misdescribe
the rule set, so you must ask for it with `--include-tests`.

The filter also leaves out a regulative rule that no decision calls, which belongs to the BPMN export, and a rule that evaluates under its own rule date (`EVAL UNDER RULES EFFECTIVE AT`), which a DMN model cannot express.
When it leaves out every decision in the file, `l4 export dmn` exits 1 and lists what it left out under each reason:

```
No decisions to export: every decision in this module was left out of the DMN model.
  - `sample prices`, `price with tax`: left out as test scaffolding, because each is used only by directives such as #EVAL and #ASSERT, or by other test scaffolding. Pass --include-tests to export them.
```

`--include-tests` is offered only for the scaffolding; it does not bring back the other kinds.
A rule with the same name as a computed field of a record (a field with a `MEANS` in a `DECLARE`) is left out too, because the checker takes it for that field, a known defect ([smucclaw/l4-ide#1038](https://github.com/smucclaw/l4-ide/issues/1038)); the list names it, and giving the rule a name of its own brings it back.
Beside other decisions such a rule is left out with no note, so do not give a rule a computed field's name.
A file with no `DECIDE` or `MEANS` at all gets a one-line refusal saying so.

**Types.** Each record (`DECLARE … HAS`) and each `IS ONE OF` becomes a DMN `<itemDefinition>`.
L4 lets you use a type before you declare it, but KIE does not load a model in which a record's field points at an `IS ONE OF` written further down the file (it reports `TYPE_DEF_NOT_FOUND`), so the export writes every type before the types that use it, and keeps your order everywhere else.
A record that refers to itself, or two records that refer to each other, is written in your order: KIE 8.44 and Camunda 8.7.6 both load and run such a model, measured on `jl4/examples/dmn/itemdef-order.l4`.
No other engine has been checked.

**Names.** Each element's `name`, the one FEEL uses and the one an engine's input keys must match, is written in ASCII letters, digits and underscores: every other character, a space or an accented letter alike, becomes an underscore, and a run of them becomes one, dropped at either end, with one put in front of a name that starts with a digit; so `two words` is `two_words` and `Größe` is `Gr_e`.
An element whose `name` had to change keeps your L4 name in its `label`; one whose L4 name needed no change, such as `plain`, has no `label`.
A name that is a FEEL keyword, such as `in` or `for`, the name of a FEEL type or built-in function, such as `date` or `list`, or the name of a FEEL function the export calls (`floor`, `ceiling`, `decimal`, `sum`, `count`, `min`, `max`, `concatenate`, `modulo`), gets an underscore at the end, so an input `GIVEN floor IS A NUMBER` is the input `floor_`, and a case must supply `floor_`.
On an input, a decision or a record field, the report gives that rename a Lossy `D-RENAME` note, because a caller that uses the L4 name reaches nothing and must use `floor_`: for an input sent as `floor`, Camunda 8.7.6 answers null and KIE 8.44 skips each decision that needs it (`Required dependency 'floor_' not found`).
A type so named is renamed the same way, with no note, because no caller sends a type's name.
Two names that come out the same get a number on the second, `amount_2`, with the same note.
A name changed only by the folding above, such as `two words`, gets no note, although a caller that sends `two words` reaches nothing in the same way (measured on both engines).
The functions are reserved because FEEL looks a function's name up among the variables first: left as `floor`, the input hid the function, and KIE 8.44 failed each decision that called a function hidden this way (Camunda 8.7.6 did not), measured on `jl4/tests-cli/fixtures/export-shadowed-builtins.l4`.

**A rule that calls another.** `adult`, with `GIVEN age IS A NUMBER`, is a decision of the model, which you can ask for by name, and it reads the input `age`.
A rule that calls it with its own input of the same name, as in `adult age`, reads that decision and that input.
A rule that gives it anything else, such as an input of another name, a field, a number written out, a sum, or each member of a list under `all` or `any`, uses a function of the model (a DMN business knowledge model) that stands beside the decision and is called `adult (as a function)`: ``adult `age of the buyer` `` is written `adult_as_a_function(age: age_of_the_buyer)`.
The function holds the rule's logic, and the decision is one call of it, so the two cannot differ.
A function whose L4 name begins with a lower-case `or` or `and`, such as `original price`, has a name that begins with a capital, `Original_price_as_a_function`, because Camunda 8.7.6 would read the `or` as an operator and refuse the whole file; its `label` keeps the L4 name.
Every rule to which such a function hands its own inputs has a function beside it too.
The exception is a rule that is called with two or more different sets of values, the caller's own input counting as one of them, as `adult age` and `adult bob`, or `adult ann` and `adult bob`: it is a function only, and you cannot ask an engine for it by name.
Mark the rule `@export` to make it a decision too, or write a rule that calls it for your case.
The mark adds that decision, and the inputs that it needs, and leaves the rest of the model as it was, so no decision service of the model includes it: ask for it by its own name.
If you export again and a caller used to send a numbered copy of an input, such as `txn_2`, look at the `D-PARAM-AS-INPUT` notes of the new report: a rule that can refuse now shares the input that it hands to another rule, only that one (`txn`) is read, and a value sent under the old name has no effect.
A called rule that can refuse, or that has a `CONSIDER` without a case, cannot be a function yet: a call that gives it values is written as L4 text, with a Blocking note ([#1286](https://github.com/legalese/l4-ide/issues/1286)).

**Values from a file you import.** `l4 export dmn` writes one DMN file and no DMN `<import>`, so a decision can read only what is in that file.
A constant defined in a module you `IMPORT` is copied into the model as a decision of its own when nothing can change its value: a `MEANS` with no `GIVEN` whose body uses only fixed values, L4's built-in operators, functions of the prelude and `daydate` libraries, and other such constants.
Each copy carries an advisory `D-IMPORTED` note, because the model now holds the value rather than a link to it: if the imported file changes, export again.

One thing is refused outright: a model that would name an `ASSUME` declared in a file you import.
A model declares inputs only for names declared in the file you export, so there would be nothing behind that name.
`l4 export dmn` and `dmn-md` write nothing and exit 1, naming the `ASSUME`, the file it is in, and the definitions whose own text in the model would name it, with the name each writes where it is an `AKA` or a full name.
To fix it, make the value an input of your file under a new name, and read that name in its place: declare a section `GIVEN`, or give each rule that reads it a `GIVEN`.
A computed field of a record takes no `GIVEN` of its own, so for one use the section `GIVEN` or a new stored field of the record.
If the value is a fixed number, text or truth value, you can instead replace the `ASSUME` in the imported file with a `MEANS`, which the export then copies.
For an `ASSUME` that takes arguments, make the result of the call an input in the same way and read that in place of the call, or write the calculation there.
Defining the function with `DECIDE` or `MEANS` in your file under a new name also exports: see [a rule that calls another](#what-they-consume) above.
(An `ASSUME` that only a function or a constant of the imported file reads is not refused this way: the call or the constant is written as L4 text, as follows.
Nor is one the model never names, such as one read only by a `WHERE` binding that nothing uses, even where another definition in your file has a name of its own spelled the same.)

Everything else read from an imported module is written as L4 text with a Blocking note, which, as the next section says, costs the whole file on both engines (with one exception given there):

- a constant that reads an `ASSUME`, `RULES EFFECTIVE DATE`, or an `IS ONE OF` value the imported module declares;
- any constant from an imported file that has errors of its own or imports a file that has (`l4 check` on your file then reports `import/module-has-errors`), even a constant that reads nothing from the part with the error: the export refuses such a file, as `l4 check` does, writes nothing and exits 1 ([smucclaw/l4-ide#1110](https://github.com/smucclaw/l4-ide/issues/1110));
- any function of your own imported module, called or passed.

The test for errors is the one `l4 check` makes of the whole closure of imports: the file you export, the files it imports and every file they import were all found and type-check.
An `IMPORT` that finds no file (`import/module-not-found`), anywhere in that closure, fails it, so nothing is exported, and the command exits 1.

A copied constant is lowered exactly as it would be in your own file, so one that has no FEEL form there has none here either: a `Date 2024 1 15` constant is written as L4 text with a Blocking note, in your file or in an imported one.
It is checked the same way too: a copied constant whose `CONSIDER` misses a case, which L4's checker warns about in the imported file, gets the same Blocking `D-PARTIAL` note it would get in yours, and so does every decision that reads it.
Before the fix for smucclaw/l4-ide#1102, a constant or `ASSUME` from an imported module, whether or not it could have been copied, was written as a FEEL name with nothing behind it and no note about it: KIE refused the file (`Unknown variable`) and Camunda answered null when the case supplied nothing under that name.
A call to an imported function was already written as L4 text.
Measured on KIE 8.44 and Camunda 8.7.6 with `jl4/tests-cli/fixtures/export-imported-constant.l4`.

## What doesn't survive

Both emit a **fidelity report**, and reading it is not optional. `Blocking` notes here usually
describe the target notation's limits rather than a defect in your file — DMN and BPMN are
substantially less expressive than L4 — which is why `--fail-on` defaults to `none`. A clean exit
means the export ran, not that everything made it across.

**One kind of Blocking note costs more than the rest.** When a DMN expression has no FEEL form, the export writes the L4 text in its place and reports `D-LITERALEXPR` (or `D-NONFEELINPUT` in a table's input).
FEEL cannot parse L4, so KIE 8.44 and Camunda 8.7.6 both refuse the whole file, not only that one decision: every other decision in it is lost too.
The note says so.
The one exception is raw L4 that happens to read as a FEEL name, such as a bare `TBD`: Camunda parses it and runs the rest, while KIE still refuses the file.
For that decision Camunda answers whatever the caller supplies under that name: null when it supplies nothing, and the caller's own value when it supplies one, whether or not the model has an input of that name.
Measured on Camunda 8.7.6, with KIE 8.44 refusing each file: with an input `TBD` given the value "oops", a decision that `MEANS TBD` answered "oops"; and on `jl4/tests-cli/fixtures/export-raw-l4-bare-name.l4`, which has no input `TBD`, a case sending `TBD` as "oops" got "oops" for the rule whose output is a bare `TBD`.
`D-NONFEELOUTPUT`, raw L4 in a table's output entry or in a record's computed field, costs the whole file in the same way, with two exceptions, one each way:
when the only raw L4 in the file reads as a FEEL name, such as a rule whose output is a bare `TBD`, Camunda parses the file and runs the rest, answering for that decision what the caller supplies under that name, as above, while KIE refuses the file (measured on `jl4/tests-cli/fixtures/export-raw-l4-bare-name.l4`).
When the only raw L4 in the file is a table's last-resort (default) output, KIE loads the file and answers null for that decision as though it had succeeded, while Camunda refuses the file.
A rule that reads that decision, or calls it as a function, goes on with the null, so its answer can be wrong: "no" where L4 says "yes", with no error.
Each rule that uses one holding L4 text, directly or through other rules, therefore has a Blocking note of its own, `D-USES-NONFEEL`, which names that one.
Measured on `jl4/examples/dmn/rounding.l4` before its functions were lowered: eight such notes, and neither engine ran a single case.
`--fail-on blocking` catches it before an engine does.

**Rounding and the prelude's aggregates.** These lower to FEEL's own functions, each checked on both engines against `l4 run`:

| L4                     | FEEL                        | why this form                                                       |
| ---------------------- | --------------------------- | ------------------------------------------------------------------- |
| `FLOOR x`, `CEILING x` | `floor(x)`, `ceiling(x)`    | agrees on negatives                                                 |
| `ROUND x`              | `decimal(x, 0)`             | both round a half to the even neighbour: 2.5 gives 2, -2.5 gives -2 |
| `sum xs`               | `sum(concatenate([0], xs))` | FEEL's `sum([])` is null; L4's `sum` of an empty list is 0          |
| `count xs`             | `count(xs)`                 | both give 0 on an empty list                                        |
| `min a b`, `max a b`   | `min(a, b)`, `max(a, b)`    | on plain numbers only                                               |

They are recognised as the prelude's, so a `sum` or `min` you define yourself is not touched.
That includes a file of your own called `prelude.l4` or `daydate.l4`: the export treats a module as the library only when it is the copy built into `l4`, or a file in the folder `JL4_LIBRARY_PATH` names whose text is that copy's, line endings aside, so a `prelude.l4` beside your file, which `l4` loads in place of the built-in one, has its calls written as L4 with a Blocking note, as a call into any other file you import is.
Either way, the library must also type-check with the files it imports: the built-in `daydate` imports a `date-compat.l4` of yours when one is beside your file, and if that file breaks it (`l4 check` then reports that `daydate` has errors), `Date` and `YMD` are written as L4 too.
The same goes for a library folder that differs from the copy built into your `l4` in any character, a comment included, though not in its line endings: if `JL4_LIBRARY_PATH` names a checkout's `jl4-core/libraries` whose files are not the ones your `l4` was built with, every call into a changed file, or into a library file that imports one, gets a Blocking note, so export with the `l4` built from that checkout, or leave `JL4_LIBRARY_PATH` unset.
An `l4` built before your last edit to `jl4-core/libraries`, an installed one among them, was built from the old files; export with one built since the edit, or leave `JL4_LIBRARY_PATH` unset (see `jl4-core/libraries/README.md`).
When the export does not take `prelude.l4` or `daydate.l4` for the library, the report names that file once, in an advisory `D-NOT-LIBRARY` note that says why; the Blocking notes are on the calls.
It asks this of these two files only, because only their functions are written as FEEL by name, so no other library file gets a note: whether or not an edited `math.l4` is taken for the library, the model is the same.
One known case passes this test that `l4 check` refuses: a library file whose own `IMPORT` finds no file at all is still taken for the library (with only `prelude.l4` and `daydate.l4` in the folder, `daydate`'s import of `date-compat` finds nothing, and `YMD` is still lowered, to the value `l4 run` prints), although `l4 check` refuses your file.
Still written as L4, with a Blocking note, and so still fatal to the whole file on both engines: `SQRT` (undefined below zero), `TRUNC` (no single FEEL function), `minimum` and `maximum` (L4 gives no answer on an empty list, while FEEL's `min` and `max` of an empty list answer null on Camunda 8.7.6 and fail the decision on KIE 8.44), and `min` and `max` over `MAYBE NUMBER`, which skip a `NOTHING`.

**The empty list.** `EMPTY` is written as FEEL's empty list, `[]`, so `count EMPTY` is `count([])` and `xs EQUALS EMPTY` is `xs = []`.
In a decision table, a rule that tests a list against `EMPTY`, such as a `WHEN EMPTY` clause of a `CONSIDER` or a guard `IF xs EQUALS EMPTY`, gets a column of its own that holds the whole test, `xs = []` (or `list_ = []` for an input called `list`, the name of a FEEL type), with the entry `true`, because the simple tests a table cell holds have no form for a list: their values are numbers, strings, booleans and dates.
Older versions of `l4` wrote `EMPTY` as the text `"EMPTY"`, which gave a wrong answer wherever it was read: no list equals `"EMPTY"`, so a test against it never held and an empty list fell to the wrong rule, and a decision that `MEANS EMPTY` answered the text.
Measured on KIE 8.44 and Camunda 8.7.6 with `jl4/tests-cli/fixtures/export-empty-list-table.l4`: 2 of 4 answers right before the change, 4 of 4 after it, on each engine.

**Days.** A date plus or minus a number of days, and the difference of two dates, need `IMPORT daydate` in L4; FEEL counts days with a duration, and the export writes one:

| L4                                             | FEEL                                       |
| ---------------------------------------------- | ------------------------------------------ |
| `served PLUS 14`                               | `served + 14 * duration("P1D")`            |
| `served PLUS n`, `served MINUS n`              | `floor(n)` or `ceiling(n)` of those days   |
| `paid MINUS served`                            | `(paid - served) / duration("P1D")`        |
| ``Day paid MINUS Day (`add months` served 1)`` | `(paid - (served + duration("P1M"))).days` |

The sum of two dates, and a number less a date, are written as L4, with a Blocking note.

**Today.** A rule that reads `TODAY` makes `TODAY` an input of the model, with an advisory `D-TODAY` note: send the day of the question with each case, or those decisions answer null.
L4 itself stops at `TODAY` unless the file says `TIMEZONE IS`, and the report then has a Blocking note on each such rule.

**Where L4 stops.** L4 gives no answer where a divisor is zero, where `MODULO` is given a number that is not whole, or where a `CONSIDER` has no branch for the value.
An engine answers null there, and a rule that reads the null may go on to an answer, because null counts as false in a condition.
So the rule, and each rule that reads it, has a `D-PARTIAL` note, which is Blocking unless every rule that reads it does so in an arm of a condition; a condition on the way, such as `IF n EQUALS 0 THEN 0 ELSE total DIVIDED BY n`, rules the stop out, and then there is no note.
With `MODULO` an engine does not answer null for a number that is not whole: it works on with the fraction and gives an answer, which no condition can catch, so there the note is always Blocking.
KIE works out every column of a table before it looks at the rows, so a column that divides carries what L4 asks first: `if n = 0 then null else total / n`.
A case that a `CONSIDER` inside an `IF` lacks has a row of its own, with null, so the table does not go on to the next arm.

**A rule that is left out.** A rule that evaluates under its own rule date is not in the model, and a rule that depends on it asks the caller for its value, as an input; each such rule has a Blocking `D-RULEDATE-UNBOUND` note.

**Numbers are not exact in DMN.** An L4 `NUMBER` is an exact fraction; a FEEL number keeps 34 significant digits.
Usually the difference is far below anything a rule cares about, but a rounding function can turn it into a whole unit: `FLOOR (x DIVIDED BY 3 TIMES 3)` is 1 in L4 at x = 1, and 0 on both engines, because one third is stored as 0.333…3.
A comparison can turn it into another answer in the same way: `x DIVIDED BY 3 TIMES 3 EQUALS x` is `TRUE` in L4 at x = 100, and false on both engines.
The fidelity report does not flag this. If a rule rounds or compares the result of a division, check the boundary cases on the engine you deploy to.

### Camunda 8: large whole numbers, and times in two zones

**A whole number from 2^63 up.** Camunda 8.7.6 hands back any whole number from 9,223,372,036,854,775,808 (2^63) up as another number, because it holds whole numbers in 64 bits; KIE does not.
The report has a Blocking `D-BIGWHOLE` note on a rule that gives a number and has such a number written in it.
A rule that only reads that rule, or that puts such a number in a record or a list, has no note of its own, and the report cannot know that your inputs will be that large.

**A date with a time.** An input that is a `DATETIME` has the type `Any` in the model, so nothing in the file says what to send.
Send a date and time with its zone, such as Java's `ZonedDateTime` or FEEL's `date and time("2024-03-01T10:30:00@Asia/Singapore")`, and send all of them in one zone.
Camunda 8.7.6 compares one instant that is written in two zones by the local time: it says that 10:30 in Singapore is later than 02:30 UTC and not equal to it, where L4 and KIE say that the two are the same moment.
The report does not flag this.
A text, such as `"2024-03-01T10:30:00+08:00"`, is compared as a text, which is right only while every one has the same form and the same offset.

### Deadlines and groups in BPMN

The recurring case for BPMN is the unitless deadline: L4 permits a `WITHIN` with no unit, and BPMN
timers require one. `--deadline-unit days` assumes days and records a note saying it did; `refuse`
emits no timer and records that instead. Neither silently invents a unit.

The other deadline the export declines is the anchored one — `WITHIN 5 OF THE JOIN`,
`OF THE DEADLINE`, `OF THE ARMING`, `OF closingDate` (see
[WITHIN](../reference/regulative/consequences.md#within)). A BPMN timer runs from the
moment its activity starts, and the exporter does not work out whether the anchor is that moment,
so it draws no timer: the boundary event is a _conditional_ event carrying the text verbatim, and
the report says so with a blocking `P-DEADLINE` that names the anchor. An anchored `WITHIN` beside
an `AFTER` is not re-anchored by it, and the `P-WINDOW-OPENING` note on the task says which shape of
closing edge it met (see [AFTER](../reference/regulative/AFTER.md#what-the-exports-do-with-it)).

A deadline written as a [calendar period](../reference/regulative/periods.md) from the `periods` library carries its unit, so the unitless-deadline policy does not apply to it.
A period of days or weeks becomes a timer of days (`WITHIN 2 days` is `P2D`, `WITHIN 3 weeks` is `P21D`, the singulars `WITHIN 1 day` and `WITHIN 1 week` are `P1D` and `P7D`, and ``WITHIN 3 `calendar days` `` is `P3D`), with an advisory `P-DEADLINE-PERIOD` note: L4 counts the period in whole calendar days, an act stamped with its last day's date being in time, while a timer runs from the moment its activity starts.
A period of months or years gets no timer, and a blocking `P-DEADLINE-PERIOD` note: L4 counts it on the calendar, to the month's last day when the month is short, and no engine's timer has been measured against that rule.
A period of days or weeks whose count is not a whole number written out gets no timer either, and nor does a period of no days (`WITHIN 0 days`), for which L4 counts an act stamped with that day's date as in time and a timer of zero would end at once; each gets a blocking `P-DEADLINE-PERIOD` note.
Only a period written out at the deadline is read: a period given by name or as an input (`WITHIN p`, `WITHIN allowed WHERE allowed MEANS 3 weeks`) is treated as any other deadline the export cannot read.
The export recognises the library's own words only from the library itself, judged as the DMN export judges it: the copy compiled into `l4`, or a file in the `JL4_LIBRARY_PATH` folder whose text is that copy's and whose imports are library files too, and in either case only when it type-checks with the modules it imports. Another module's function of the same name is treated as any other deadline the export cannot read; a word from a `periods.l4` that is not the library gets no timer and a blocking `P-DEADLINE-PERIOD` note that names the file.

A rule written for a group — [`EVERY`](../reference/regulative/EVERY.md) — is drawn as a
**multi-instance** activity: one run per member of the group, all live at once, which most modelers
show as three small parallel bars. Who is in the group is only known when the rule runs, so the file
says "many, in parallel" and never says how many.

**Which activity is multi-instance depends on the join line, and the two are different diagrams.**

- `ONCE ALL HAVE` — a **barrier** — marks the _task_. A multi-instance task takes its outgoing flow
  once, after the last instance finishes, which is exactly what the barrier means. Everything after
  the task is drawn once, for the group, because that is what the rule says.
- `UPON EACH` — a **fork** — draws a **sub-process**: a box around the member's act, its deadline,
  and everything that follows it, with the multi-instance marker on the box. Each member gets their
  own copy of the whole thing. That is what makes "once per member" drawable at all; marked on a
  task, the continuation sits outside and can only fire once.

An empty group is worth knowing about, because the two answers differ and both are right. A
multi-instance activity over an empty list finishes immediately and its outgoing flow **is** taken.
For a barrier that is correct — "all zero of them have acted" is vacuously true, so what follows
happens. For a fork the continuation is inside the box, so with nobody in the group nothing runs,
and the rule simply ends. Before this export drew the sub-process, a fork with an empty group drew
an obligation that nobody owed.

**The group's list.** The activity loops over a process variable the file declares and names
`<rule>_<member>_cast`. An engine or a modeler has to put the actual members in it before the diagram can
run, and the `P-CAST` note says so. Read that note before you fill it in: **the list the rule draws
from is not the group.** `EVERY Tenant t IN everyone` means "every tenant among `everyone`", so if
`everyone` also holds the landlord, seeding the variable with `everyone` starts one run too many —
a run for somebody the rule does not bind. The variable is named for the rule rather than for the
list precisely so that it does not invite that.

The notes that go with a quantified rule:

- `P-CAST` (advisory): the file cannot say how many members there are, only that there are many.
  The note names the list the L4 draws from, and what narrows it — the group word, the `WHO`
  condition, or both.
- `P-FORK-JOIN` (lossy): a sub-process finishes when every member's run has finished, and only then
  is its outgoing flow taken. The rule has no such moment — under `UPON EACH` each member runs
  independently and the group never regroups. It makes no difference while each member's
  continuation ends inside their own copy, which is what this export draws; it starts to matter if
  a fork's continuation ever feeds flow shared with something outside the box.
- `P-FORK-LANES` (advisory): the parties inside the box are not drawn as lane bands, because a lane
  can only name the elements of the diagram it sits in and these are one level down. Each element
  inside still names its party in its own documentation.
- `P-JOIN-DEADLINE` (lossy): the join line had a `WITHIN` of its own beside the act's, and only the
  act's is drawn as a timer.
- `P-PROHIBITION-FIRST` (advisory): a `SHANT` **barrier** completes on the **first** member's act,
  since one act is the breach. Without that, "completes when every director has sublet" would
  exonerate the first one. It is not filed on a `SHANT` fork, whose activity is the box and which
  carries no such condition — each member offends severally, and completing the box on the first
  act would cancel the rest.
- `P-PROHIBITION-EMPTY` (lossy): the same condition inverts on an **empty** group. A multi-instance
  activity over an empty list completes at once, and for a prohibition that completion is the
  breach arm — so the diagram ends breached with nobody having done anything, where the rule says
  an empty group is fulfilled because nobody is bound. Reachable rather than theoretical: jBPM runs
  the file that way if you supply no list.
- `F6` (lossy): **the breach does not say who breached it.** A group obligation that fails under
  `ONCE ALL HAVE` fails once, for the group, and the run works out which members failed and lists
  them — one entry per failure, so a member who failed in two ways is named twice, each entry saying
  what that member owed and when it was due. The diagram has one end event for the whole group, and
  BPMN has nowhere to put a list of parties on an end event, so it records that the group breached
  and stops there. That end event looks the same whether one member fell short or all of them.
  Filed only where the group really can breach: a `MAY` group with a `HENCE` and no `LEST` has no
  breach of its own, and does not get the note. It is not filed on a fork either, where each
  member's breach is its own event — what a fork loses is which member reached it, and the boundary
  event it goes through says "a member breached" for exactly that reason.

  **And it says more when the end event is not only the group's** — naming the other arms, and whose
  lane each sits in, rather than saying so in general terms. A breach terminal is shared two ways. A
  group obligation beside another promise sends both breaches to one end event, and so does a group
  whose `HENCE` obliges somebody who can then breach in turn: `tenancy-barrier` is the second shape,
  where `End_3` is reached from the tenants' deadline and from the landlord's, and the note reads
  "`Boundary_1` (theLandlord) also ends at this very event". Its `lost:` line says what that costs,
  which is more than the note's first version admitted: not just which member fell short, but
  **whether a member fell short at all** rather than the landlord.

  Two group obligations can also converge on one end event, and then the note says it does not even
  say **which group** — naming both arms. That is one note, not two: it is filed once per end event,
  because an event two groups reach is one loss with two causes.

**A breach by one member does not end the others**, and getting that right takes two things, not
one. Inside the box a breach is an _escalation_ thrown out to a non-interrupting event on the
boundary, because BPMN's error events always interrupt and an error thrown inside one member's run
would cancel every other member's. And the end event that escalation reaches is a **plain** end,
not an error end — for the same reason one step further out. An error end event does not consume
one token and leave the rest running: it ends every active thread in the process, which includes
the members still going. So a breach that had correctly escaped one instance without interrupting
its siblings would have killed them one flow later, and a duty another member had already earned
would have vanished from the diagram. What the boundary cannot tell you is _which_ member
breached; it says only that one did.

The cost of that plain end is declared as `P-FORK-BREACH-UNMARKED` (advisory): the end is still
named Breach and is still reached only by a member's breach, but it no longer carries the
machine-readable error marking a single-party rule's breach does.

**The rule's own verdict is not drawn, and that is deliberate** (`P-FORK-VERDICT`, lossy). Each
member's run ends inside the box, at that member's own Fulfilled or Breach, and the rule is
fulfilled only if every member's is. BPMN can take the box's outgoing flow when every instance has
ended — which is what the file draws, and why that end event is named "every run has ended" rather
than "Fulfilled" — but it cannot make that terminal depend on _how_ they ended without a variable
this export does not invent. Declining to draw an aggregation it cannot compute is the same choice
made for `loopCardinality` and for an unprovable gateway.

**A permission's timer ends the rule fulfilled**, rather than leading into what follows: a
resolution that did not pass creates no duty to publish it, and under `UPON EACH` what follows
arises only from a member's act (measured 2026-09-16, `jl4/examples/ok/every/run-modals.l4` §7 —
nobody approves, the chair publishes late, and the run is `FULFILLED`). The same holds for a plain
`PARTY … MAY`: a permission with a `WITHIN` gets an ordinary boundary timer whose arm ends the rule
fulfilled. (Before 2026-09-17 the single-party case had no such arm in the state graph, and this
exporter synthesised one and sent it wherever `HENCE` went — which drew a duty on somebody else
arising from a permission nobody exercised. `jl4/examples/bpmn/option.l4` is the witness.)

Until 2026-09-15 the export could not tell the two join lines apart at all, and said nothing about
it; until 2026-09-19 it drew a fork as a marked task, reporting the difference as `P-FORK` and
`P-FORK-CANCEL` rather than drawing it. **If you have a `.bpmn` of a quantified rule from before
those dates, re-export it** — the newer file is a different diagram, not a relabelled one, and it
is the one an engine will accept.

A rule that hands over to another rule by name — ``HENCE `the receipt` `` — is drawn through into
that rule since 2026-09-16 (before, the flow stopped at a dangling end, and the report said
`P-DANGLING`). Two consequences to know about:

- `P-CYCLE` (lossy): a rule that renews itself, or two rules that hand over to each other, is a
  loop, and BPMN draws loops. What this export's layout cannot do is place a node on a loop by
  "how far along it is", so inside the loop left-to-right no longer means later. The diagram is
  still valid and still sound; only the reading of the horizontal axis is lost.
- Two branches of one `RAND` or `ROR` that both hand over to the **same** rule get a copy of
  that rule each, because the L4 runs two instances of it concurrently (`z RAND z` is two `z`s).
  A hand-over reached twice on one path — the `HENCE` and the `LEST` of one obligation, or a rule
  reached again from further down — lands on one node, which is how a loop comes out as a loop.
  (The first cut of this change, on the same day, landed the sibling branches on one node too,
  and `etc/check-bpmn-soundness.mjs` reported that as an unsafe net; that was a defect in the
  drawing, not a property of the rule, and no released export ever drew it.)

If you have a `.bpmn` of a rule that hands over by name from before 2026-09-16, re-export it.

## A contract that can be ended

`l4 export bpmn` refuses a rule with [`UNTIL` or `EXPIRES`](../reference/regulative/UNTIL.md) in it: "has a part that UNTIL or EXPIRES can end, and this export cannot write that yet".
It exits 1 and writes no file.
The [state graph](../reference/regulative/STATE-GRAPH.md) does draw it.

## A terminating end beside concurrency has to be declared

One kind of loss is checked mechanically rather than left to the report, because it is the kind a
reader of the diagram cannot see and will not think to look for.

Some end events **stop the whole run**, not just the path that reached them. An uncaught error end
is one, and so is a terminate end. If the diagram also has more than one thing happening at once —
two branches of a `RAND`, or several members of an `EVERY` — then reaching that end throws away
whatever the others still had to do. A duty one party had already earned disappears from the
diagram, one flow after it was drawn.

So: **where an exported diagram has an end event that stops the run and really can throw away a
token somebody else was still holding, the fidelity report has to say so.** If it does not,
`etc/check-bpmn-soundness.mjs` fails the file — it is a `FIDELITY` finding, distinct from the four
liveness properties, and the four will all say PASS above it.

**"Really can" is measured, not assumed**, and the distinction is the whole difference between a
useful check and one nobody can satisfy. The checker plays the token game, and for each such end
event it asks: over every state in which this end event can fire, how many tokens were in flight
besides the one it consumed? If the answer is none, the end event forfeits nothing and nothing is
owed — a breach deadline hanging off a task that runs _before_ a split is exactly that case, and the
checker says so out loud rather than staying silent:

```
info  End_6 "Breach" can only fire while it holds the last token in flight, so it
      discards nothing and owes no declaration
```

An earlier version of this rule asked only whether the diagram was ever concurrent _anywhere_, which
failed that file with nothing its author could have written to fix it. The witness is committed as
`jl4/examples/bpmn/sound/terminate-upstream-of-split.bpmn`.

**What counts as saying so** is a `lossy` or `blocking` note in the `<name>.fidelity.txt` beside the
file, filed **on the end event itself, or on the junction that made the discarded tokens concurrent
with it** — the parallel split, or the multi-instance sub-process whose copies run side by side. Any
other element is refused, including ones the loss passes through.

That sounds like a technicality and is the opposite of one, because **a note about a neighbouring
loss is not a declaration of this one.** `tenancy-fork-beside-party` is the case that proves it. It
draws a cast of tenants inside one branch of a `RAND`, so its report carries a true `P-NOJOIN` on the
split: the two branches were not joined, and one of them reaching BREACH abandons the other. That note
declares the loss of _the other branch_, and it is accepted for exactly that. Give the cast's own
breach end an error marking, though, and a second loss appears which the split cannot see: one member
of the cast cancelling **another member**. The junction there is the sub-process's multiplicity, and
since no element in a BPMN file names one member's run, the only place that loss can be declared is
the end event. Two earlier versions of this rule accepted the `P-NOJOIN` for it and scored the file
sound — which is the very defect the rule exists to catch, so the file is committed as
`jl4/examples/bpmn/unsound/refork-beside-party-cross-instance.bpmn` and the gate now fails it.

The severity matters for a different reason: an `advisory` note is by definition one that forfeits
nothing, and the exporter has a note that is filed on precisely the right element, matches the
wording, and is advisory — `P-FORK-BREACH-UNMARKED`, which describes an error marking the end event
does _not_ carry.

What the check does not do, so that nobody has to find out the hard way: it does not judge whether a
note's prose is _about_ this loss. No text test can. It insists on the two things it can check — the
element and the severity — and then, as a courtesy filter, that the note states the loss in one of a
short list of recognised forms. That list is no longer what decides anything: with the element test
structural, removing the list entirely moves no verdict in the corpus.

**A diagram with no fidelity report beside it cannot be judged, and says so** — in those words, with
exit 0, because the rule was not run rather than passed. That is deliberate: `--fidelity-report` is
optional, so the same XML would otherwise be sound or unsound depending on whether somebody passed the
flag, and anyone checking a diagram they were handed — from Camunda Modeler, from a counterparty —
would get a failure about a missing file rather than about their diagram. Emitting with
`--fidelity-report` is what puts the file under the rule; for a hand-written diagram you can write the
sidecar by hand, which is what the two `jl4/examples/bpmn/sound/` fixtures with a real loss now do.

Today the report says it as `P-NOJOIN`, whose wording is the one the rule was written from: a branch
here can reach BREACH, "whose error end abandons its siblings rather than waiting for them", filed
against the split that forked the branches. Of the sixteen committed BPMN goldens, two are that
shape — `offering` (up to 3 tokens thrown away) and `tenancy-fork-beside-party` (up to 4, at two
members). Eight more have such an end event and measurably discard nothing; the remaining six run
several things at once and have no run-stopping end event at all.

Why this is a hard check and not another note: the gate had been **printing the evidence on every
run**, as `121 marking(s) can reach completion ONLY by terminating`, and scoring the file sound —
correctly, because terminating is a legitimate way to finish. The defect it was describing went
unnoticed for four days and was found by a reader, not by the gate. A number reported in a severity
class nobody triages is not a check.

## A default: neither notation carries one

`TYPICALLY`, which gave a name a default (the value to use when nothing supplies one), has been removed from L4; see [Defaults without `TYPICALLY`](../reference/types/defaults-without-typically.md).
Neither DMN nor BPMN has anywhere to put a default, and the two exports used to report each one they could not carry, at lossy severity (`D-TYPICALLY`, `P-TYPICALLY`).
A usual value is now written in the rule, as a `MAYBE` input with a fallback.
What the DMN export does with that shape is under [what has no replacement](../reference/types/defaults-without-typically.md#what-has-no-replacement-yet): it writes the fallback into the decision, with a `lossy` note (`D-MAYBE-NULL`).

What an evaluation of a DMN model gets when it leaves an input out is up to the engine, and the two the export is checked against disagree.
A DMN `inputData`, a business knowledge model parameter and a record's `itemComponent` have no default.
For a top-level input, **Camunda 8 reads `null`, and KIE reports a model error and skips every decision that needed it.**
For a component of a record they agree, in the quieter direction: **both read `null`, and neither says a word**.
A decision that multiplies the missing component answers `null`, and KIE reports that decision as succeeded.
Worse, a decision table over a missing input does not fail on Camunda: `null` matches no condition, so the table falls through to its `OTHERWISE` row, and answers confidently with a number the source never gave.
These were measured on Camunda 8.7.6 and KIE 8.44.0.Final, with an exhibit that carried a `TYPICALLY` and has since been deleted.
So supply every input the model declares, and do not rely on its omission to mean a usual value.

A BPMN process draws no data: a `PROVIDED` condition becomes an opaque `conditionExpression` (`F4`), which reads whatever the process instance holds, so an instance that never set the variable does not get a usual value either.

## When a decision can refuse

[`REFUSE`](../reference/control-flow/REFUSE.md) is how an L4 rule says **"the model does not cover
this"** — a determinate outcome that is neither a value nor an error. A rule that reaches one stops,
with the author's sentence, and no other rule can catch it. It is what you write for the day before
a statute commenced, or for a case its drafters never addressed.

**DMN has no such outcome.** Its whole vocabulary for "no answer" is FEEL's single `null`, and that
same `null` also spells "there is none" and "the engine could not compute it". So the export has to
choose, and this is what it chose.

**A refusal becomes `null`, and the reason travels with it.** A refusing row keeps its place in the
table and answers `null`; the author's sentence goes on that row's `<description>`, reading
`OTHERWISE — REFUSE: no fee is prescribed before commencement on 1983-01-01`. A decision whose
_whole body_ refuses becomes a boxed `null`, and the sentence goes on the `<decision>`'s own
`<description>`. Nothing is deleted from the artifact: deleting the refusing row answers `null` too
— that was measured on both engines — and it would take the reason with it.

**The fidelity report names it, at a severity that depends on who reads the answer.** Every decision
that can refuse — because it contains a `REFUSE`, or because it calls something that does — gets a
`D-REFUSE` note carrying the reason:

| severity     | when                                                                                |
| ------------ | ----------------------------------------------------------------------------------- |
| **Lossy**    | every caller consumes it from an `IF`/`CONSIDER` arm, so a guard can fence the null |
| **Blocking** | some caller consumes it unconditionally, or nothing calls it at all                 |

The second row is the one to act on: nothing downstream can tell that `null` apart from an answer.
`--fail-on blocking` turns it into a non-zero exit.

**A refusing decision is evaluated even when nothing reaches it.** A DMN `<decision>` is a node in a
graph, not a branch of an expression, so an engine evaluates it whenever it evaluates the model. A
named refusal therefore comes back `null` in _every_ result, including the runs where no rule
reached it. That is not a defect in the export; it is what a decision requirements graph is.

**One shape needed a repair, and it is why this is measured rather than reasoned about.** When the
refusing decision returns an enum, its table declares the domain in `<outputValues>` — and `null` is
not in that list. The two engines disagreed about what that means: KIE 8.44.0.Final enforces the
list at run time and **fails the decision**, while Camunda 8.7.6 returns the `null` silently. One
file, two answers. So the export adds `null` to _that table's_ `<outputValues>`, which makes both
engines agree, and records a `D-OUTPUTVALUES-NULL` note saying it did. The enum type's own declared
domain is left exactly as L4 wrote it: only the table that can decline says that it can.

**Limits, stated plainly.**

- A DMN engine cannot tell you _which_ refusal it hit, only that the answer is `null`. The reason is
  in the artifact for a person to read, not in the result for a program to branch on.
- Refusal is order-dependent under lazy `AND`/`OR` in L4 (`FALSE AND x` answers, `x AND FALSE`
  refuses) and FEEL's logic is not, so a refusal buried inside a boolean can move.
- The **markdown carrier** (`export dmn-md`) cannot carry a refusal at all. dmnmd's cell grammar is a
  number, an integer range, or a bare token, with no `null`, so a refusing table is **omitted** (as is
  one with the text `"-"`, which dmnmd reads as the cell that matches anything). A
  bare `null` cell would be read back as the _string_ `"null"`, which is the one outcome worse than
  omitting the table. The omission is not silent: the markdown itself carries an
  `<!-- OMITTED: … -->` marker naming each dropped decision and why, and the fidelity report
  carries the located list with codes. Note that `export dmn-md` still **exits 0** — read the marker,
  or pass `--fail-on blocking`.
- `l4 verify` does not model refusals: it analyses a rule that may refuse as it does any other, and marks it as one that may refuse, except that a rule whose only refusal is the prelude's `TBD` is not marked and is warned of; see [REFUSE](../reference/control-flow/REFUSE.md).

The worked example is `jl4/examples/dmn/refuse.l4` — one of each position a refusal can occupy — and
`jl4/examples/dmn/refuse.cases.json` runs it through both engines in CI.

## Where to look

- **Worked examples:** `jl4/examples/dmn/` and `jl4/examples/bpmn/`, both with goldens and
  committed fidelity reports so you can see what a real report says.
- **Design and rulings:** `DMN-EXPORT-PROGRAM-MODEL-SPEC.md` under `specs/`.
- **Evidence:** the DMN goldens are executed in CI against **two independent engines**, KIE and
  Camunda, and the BPMN output is checked for soundness — so the exports are validated against
  real implementations rather than against our reading of the standard.

A further, optional check is [dmn-check](https://github.com/red6/dmn-check) 1.4.0 (Apache-2.0), a linter that reads a DMN file's structure, such as duplicate or shadowed rules, missing types and the shape of the decision graph, and never runs it.
Run `etc/dmn-check/run.sh FILE.dmn` on one export, or `etc/dmn-check/run.sh --corpus` to run `l4 export dmn` over every `.l4` file under `jl4/examples` (except those below a `not-ok` directory and `*.evaldiff.l4` scratch files) and check the ones that export, using the `l4` on your `PATH` or in `DMN_CHECK_L4`.
It needs Maven and a JDK 21 or later, which it finds itself (`DMN_CHECK_JAVA_HOME`, else a fixed list of install paths; it does not read `JAVA_HOME` or look for a `java` on `PATH`), and its first run downloads dmn-check and its dependencies from Maven Central.
It is not run in CI, and it prints one `skipped:` line and exits 0, rather than failing, when Maven, a JDK 21 or later, `shasum` or `sha256sum`, or (with `--corpus`) an `l4` is missing, or when it is offline and has not yet downloaded dmn-check.
Read what it says as evidence and not as a score: it speaks Camunda 7's vocabulary, so on the 2026-10-30 run about 94% of its 5,677 findings on 488 exported files were dmn-check's own model or opinion and not a problem in the rules or the export (for example, it cannot parse the type `number` or a function call, it reads a decision service's input reference as an input with no id, it asks for a type on every output where DMN 1.3 makes one optional, and it expects one connected graph with a single final decision).
`etc/dmn-check/README.md` sorts every kind of finding into real, exporter and dmn-check, with the evidence for each.
