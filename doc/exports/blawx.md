# Blawx

## What Blawx is

[Blawx](https://github.com/Lexpedite/blawx) is a web-based, **visual** rules-as-code tool aimed at people who
know the law but do not write code. Instead of typing syntax you assemble rules from drag-and-drop
blocks in the browser, describe the concepts your rules talk about, and then ask questions of them.

Underneath the blocks is **s(CASP)**, a goal-directed answer-set programming system. That choice is
what gives Blawx its distinctive abilities, because s(CASP) does not merely return an answer — it
can explain how it got there, and it can reason about facts it has not been told.

In practice a Blawx project gives you four things:

- **A justification tree in natural language** for every answer — not a log, but a readable
  account of which rules fired and why.
- **A scenario explorer** that walks a user through the facts a question needs.
- **Hypothetical, or abductive, reasoning**: rather than only answering "given these facts, what
  follows?", it can answer "what would have to be true for this outcome to hold?"
- **An application programming interface** (an **"API"**) per rule — a web address
  another program can send a question to, in the widely used REST (representational
  state transfer) style.

## Why compile L4 to it

Blawx is the export that gives back the most L4 does not already have. The compiler's central move
is **relationalization**: an L4 decision that _returns_ a value becomes an s(CASP) relation where
the result is one of the arguments, and expression trees become conjunctions of goals. That is
what makes the logic-programming abilities above available to rules you wrote in L4.

- **Explanations you can hand to a claimant.** The justification tree is the thing most rules
  engines cannot produce and most legal users most want.
- **Ask the question backwards.** Abductive reasoning lets you ask what facts would change the
  outcome — a question a forward evaluator cannot answer.
- **A subject-matter expert can inspect _and edit_ the rules without reading L4.** The blocks view
  is legible to a domain expert — and an emitted project opens in the real Blawx editor and saves
  back **byte-identical**, so their edits are not fighting a generator that rewrites the file
  underneath them. That is what makes Blawx a genuine review-and-edit surface rather than a
  one-shot dump.
- **The explanation cites the statute.** Workspaces are anchored per `@export` decision with
  synthesized rule text, and the identifiers Blawx regenerates line up with the emitted workspace
  names — so the justification tree points back at the source provision, not just at a rule name.
- **Defeasibility has somewhere to live.** Blawx expresses rules that defeat other rules directly,
  which is the structure L4's `SUBJECT-TO`/`NOTWITHSTANDING` spec _proposes_ — **proposed, not
  implemented**. `UNLESS` is the shipped L4 operator today.

## The command

```
l4 export blawx FILE
```

Compiles the decision-rule subset of `FILE` to a Blawx project and prints the `.blawx` project
file — written in YAML (a plain-text data format) — to standard output. The s(CASP) program is written alongside it only when you pass `--output`.

| Flag            | Effect                                                                       |
| --------------- | ---------------------------------------------------------------------------- |
| `--output FILE` | write the `.blawx` project file to `FILE`, and the s(CASP) dump alongside it |
| `--scasp`       | emit the concatenated s(CASP) program instead of the `.blawx` project file   |
| `--roundtrip`   | self-check: emit, parse back, and assert the two agree                       |

The reverse direction is its own command, `l4 import blawx FILE`, which **reads** a `.blawx`
project and lifts it back to L4:

| Flag            | Effect                                                   |
| --------------- | -------------------------------------------------------- |
| `--output FILE` | write the lifted L4 to `FILE` instead of standard output |
| `--parse-only`  | parse and report without lifting                         |
| `--reemit`      | re-emit the `.blawx` from what was parsed, instead of L4 |

`--scasp` is the one to reach for when debugging: it hands you the logic program itself, which you
can run against an s(CASP) system directly without going through the Blawx user interface.

## The only two-way export

Blawx is the **one** backend that reads its own format back. `l4 import blawx` parses a `.blawx`
project and lifts it to L4, and `--roundtrip` checks that emitting and re-importing round-trips
faithfully.

This matters if you have existing Blawx work: it is a migration path in, not only a projection
out. Every other export on these pages is one-way.

**How much it reads, as of 2026-09-02.** What comes back is measured rather than assumed. Three of
Blawx's own shipped examples live under `jl4/examples/blawx/imported/`: **bird** (the defeasibility
tutorial, where sections defeat one another), **beard_tax** (a number-valued attribute and the
comparisons on it) and **Rock Paper Scissors** (objects related by two- and three-place predicates,
a rule that quantifies over "the other player", and a test that declares its own objects). All
three lift to L4 that type-checks, and the tier-1 harness puts each of their queries to real
s(CASP) and to the L4 engine and compares the answers.

The fragment is a **universe of objects** under predicates of any arity, plus **value-typed
attributes**: a `number` attribute becomes an optional field with two readers — "is it set?" and
"what is it?" — and a comparison on it becomes an ordinary L4 comparison, while a category-valued
attribute is a binary predicate over the universe. A section's **paragraph** canvases
(`sec_1__para_a_section`) fold into their numbered parent, which is warned about and keeps the
paragraph's own eId on the decision's `@ref` line — and an `overrules` the fold cannot carry across
unchanged is refused rather than folded, because Blawx keys defeat on the exact section.

What does not come back yet is a list, not a guess — the import refuses one construct at a time,
by name. Rules that _compute_ an attribute's value, arithmetic, and the date and event layers do
not lift. A test canvas asking for **hypothetical** reasoning (Blawx's `#abducible`) is dropped,
because abduction is not evaluation; the reason is written into the lifted file where that test's
`#EVAL` would have been, so you can see what you did not get without re-running anything.

A file this exporter wrote does not always lift back.
If a rule of your module negates an input, or negates a decision (which the export writes as rules over negated inputs), the import can stop with "the lifted module does not typecheck".
A classically negated input has no image in the lifted L4 yet.

## What it consumes

The **decision-rule subset**, relationalized. Because the target is a logic program rather than a
function, the shape changes more than in the other exports: a decision's result becomes an
argument position, and the body becomes a conjunction of goals to satisfy.

## How `NOT` is written

s(CASP), the reasoner under Blawx, has two kinds of "not".
**Negation as failure**, written `not p`, means "`p` cannot be shown".
It holds when nobody has said that `p` is true, whether or not anyone has said that `p` is false.
**Classical negation**, written `-p`, means "`p` is shown to be false".
It holds only when `-p` has been stated, or can be worked out from rules.

L4 stops, and says which value it needed, when a rule reads an input that nobody has answered.
The export therefore uses classical negation wherever a rule says `NOT`, because negation as failure would turn an unanswered input into a "yes".
The s(CASP) dump says so in its header.

| In your L4                                                      | In the s(CASP)                                                                   |
| --------------------------------------------------------------- | -------------------------------------------------------------------------------- |
| `NOT` over a comparison                                         | the opposite comparison: `AT LEAST 18` becomes `blawx_comparison(Age,lt,18)`     |
| `NOT` over an input (a record field, or an `ASSUME`d predicate) | `-p(X)`, which the scenario supplies by denying the input                        |
| `NOT` over a decision that other rules of the module define     | `-p(X)`, a rule worked out from the decision's own rules and written beside them |

Take a decision `may enter` that holds when ``NOT p's `is in disgrace` ``, where `is in disgrace` holds when the field `is banned` does.
Beside the rule that defines `is in disgrace`, the export writes the rule that says when it is false:

```prolog
according_to(sec_2_section,-is_in_disgrace,P) :- person(P),
-is_banned(P).
```

A person nobody has said anything about gets no model for `may_enter`, and so does a person who is banned.
A person who has been denied as banned gets one.
The shipped example is [`negated-decision.l4`](../../jl4/examples/blawx/negated-decision.l4).

The complement of a decision holds when every one of its rules fails, so it is built rule by rule.
A rule that fails in more than one way, such as an `AND` whose conditions can each be false, gets a helper rule of its own, named after the decision and the number of the rule.
The helper is not declared to the scenario editor, because nobody states a fact about it.
A condition counts as the one that makes a rule fail only if every condition before it holds, in the order you wrote them.
L4 decides an `AND` or an `OR` from either side, so for `NOT (a AND b)` with `a` unanswered and `b` denied L4 answers `TRUE` and the export has no model.
The export can say less than L4; in every shape checked, it did not say more.

The `interview` test, which asks "what would have to be true?", declares each boolean input abducible both ways, as true and as false.
A rule that negates an input or a decision can only be satisfied there by assuming the input false.
Run under s(CASP) 1.1.4, the interviews for `rodents.l4` and `alcohol.l4` find an answer with both declarations and none with only the positive one.

## What doesn't survive

Two different things happen, and it matters which one you are looking at.

**Blocking — the compiler refuses**, with a named diagnostic and nothing emitted. Each of these has
a fixture under `jl4/examples/blawx/not-ok/`:

- a `DATE`-sorted field or argument (v1)
- a `STRING` sort anywhere in a **lowered** predicate's signature — field, parameter or result, and
  including a derived predicate small enough that Blawx never declares it. (A `STRING`-signed
  helper that nothing exported reaches is pruned before the check ever sees it, and so compiles;
  nothing string-typed reaches Blawx either way.) Blawx's attribute-type dropdown is a closed
  list — boolean, number, date, time, datetime, duration, list, and the categories you declared —
  so a string-typed field has no value type to be declared under. Write an enum
  (`DECLARE … IS ONE OF …`) if the values are a fixed vocabulary, or drop the field if the string
  was only carrying identity: a record is already a category, and Blawx tells objects apart by
  atom. String _literals_ in a rule body are fine, and survive as atoms you can compare for
  equality; so is a `LIST OF STRING`, which is declared under the untyped `list` type.
- more than ten arguments — a Blawx relationship block's ceiling
- fewer than three, unless the shape is attribute-like (one category-sorted parameter plus an
  optional result); Blawx relationships start at three
- a subjectless nullary input
- **unstratified negation** — a cycle through a negation. The shared middle-end admits it; the
  Blawx leg is where it is refused.
- **a `NOT` over a decision for which the export builds no complement.**
  The complement is worked out from the decision's own rules, and the export builds none for:

  - a recursive decision;
  - a decision with no rules, such as one defined as `x AND FALSE`, which the relational form reduces to nothing;
  - a decision whose rule has a pattern or a repeated name among its arguments, such as `x FOLLOWED BY rest`;
  - a rule that tests a bare `BOOLEAN` value, or reads a boolean field without testing it for `TRUE` or `FALSE`;
  - a rule that reads a value the export cannot tie to a field or to a call (a choice of "some item", whose complement would be "for every item"), or that checks a calculated value against something already known;
  - a decision that depends on a list collected from input fields.

  The refusal names the decision and the rule that negates it, whether that rule negates it directly or through another decision, and the export does not write `not` instead.
  The fixtures are `negated-recursive.l4`, `negated-indirect.l4` and `negated-collected-inputs.l4`; the other shapes have none.
  For every shape but the last, write the negated condition out in the rule that needs it, or state the decision the other way round.
  For the last, that does not help: see "Emitted, and narrower than L4" below.

- **`EQUALS` (or a disequality) on two whole records** — including records inside a `LIST OF` or a
  `LIST OF MAYBE`. L4 compares records by value, Blawx compares objects by atom, and the test
  flattening gives each _occurrence_ of a record value its own object — so two structurally equal
  records reach the reasoner as two different atoms, and two structurally equal lists of them reach
  it as two lists of different atoms. Until the flattening shares one object per distinct value,
  this is refused rather than emitted, because the emitted version runs and quietly answers
  differently. Say the rule once per slot (which needs no identity at all), or compare an enum- or
  number-valued field of the two records. This does **not** apply to a category you introduced with
  a bodiless `DECLARE T` (or the older `ASSUME T IS A TYPE`): it has no fields to compare structurally, its values are plain atoms on
  both sides, and `EQUALS` on two of them still compiles. It **does** apply to a record type you
  reached through `IMPORT`: the imported sort arrives with a printed name and no identity behind
  it, so the compiler cannot tell whether it is a record, and it refuses with a message that says
  so rather than guessing.
- **a character clean-law cannot read in a section's prose.** The `rule_text` the exporter
  synthesises is parsed by clean-law on import, and its text grammar accepts only
  ASCII (American Standard Code for Information Interchange — the plain unaccented letters,
  digits and punctuation), so one character above U+007F ends the parse there and every later section's canvas is left belonging to
  no section of the Act — a document that imports and stores without complaint and is quietly
  wrong. The punctuation legislation actually contains is folded for you (em and en dashes, curly
  quotes and apostrophes, the ellipsis, the non-breaking space, the section sign), so a
  legislation.gov.uk paste works; what is left is refused, naming the codepoint and the decision.
  For the same reason a section's text may not begin with a digit unless it is the section number
  itself: prose that merely starts with a numeral is quoted for you, and a genuine sub-provision
  index (`4. 5. …`) is refused, because Blawx v1 has no sub-provision anchor.

**Lossy — the compiler emits anyway and tells you what it dropped.** The one to know is
`TYPICALLY`, which is deprecated, to be removed (see [Defaults without `TYPICALLY`](../reference/types/defaults-without-typically.md)). Blawx has no default machinery, so a default is **not carried**, and the export says so
for every place one can be written:

- on a rule's own `GIVEN`: a rule's inputs are arguments of its predicate, which the caller always
  supplies, so nothing applies the default;
- on a record field: a Blawx attribute is a fact asserted about an object, or left out, and has no
  default;
- on the field of a sum type's constructor: a Blawx constructor is a term whose payload is positional,
  so the field has no default either;
- on an assumed input (an older `ASSUME`, or a section `GIVEN` that reaches here as one): the name
  becomes an input predicate, and the default is deliberately **not** seeded, because seeding it
  "would answer the question the target's interview exists to ask". That is a design decision
  rather than a limitation: Blawx's whole value is asking the user, so pre-filling their answer
  would defeat it.

Each dropped default is one `R-TYPICALLY` note, in two places: on **standard error** when you run the
command, and as a `%` comment line in the **header of the `.pl` dump** (so a saved file carries it
too; the `.blawx` YAML is a fixture stream and is left byte-for-byte as it was):

```
l4 export blawx: 2 TYPICALLY defaults not carried — Blawx has no default machinery
fidelity report — Blawx
  [R-TYPICALLY] lossy — timeout  (defaults.l4:18:5-37)
      the field `timeout` of `Config` carries TYPICALLY 30, which is dropped: a Blawx attribute is a fact asserted about an object, or left out; it has no default
      lost: the default value: an object with no such fact has none
```

```
% lossy R-TYPICALLY — timeout: the field `timeout` of `Config` carries TYPICALLY 30, which is dropped: …
```

A module that writes no `TYPICALLY` prints nothing and its `.pl` header is unchanged. The channel
prints a loss, by severity and not by code: any note the lowering raises at `blocking` or `lossy`
severity, and `R-TYPICALLY` is the only one it raises for the modules in this repository today. The
advisory notes the lowering keeps (a sort recovered from how the name is used, a disjunction it
factored) are not printed. A scalar section `GIVEN` with a default never gets as
far as a note, because Blawx refuses a section input with no category to hang it on (an "input
predicate with no category subject"); the older `ASSUME` spelling of a predicate over a category
does, and says so.

Worth setting beside [docassemble](docassemble.md), which consumes `TYPICALLY` as a `default:`
prefill. The same L4 annotation is honoured by one interaction backend and deliberately dropped by
the other, and both are right for what they are for. What neither may do is lose it quietly.

**Emitted, and narrower than L4: a total over a list collected from input fields.**
A decision such as `sum (map (GIVEN i YIELD i's price) (b's items))` is collected over the items whose `price` has been answered.
If one price is missing, the total is smaller than L4's would be, and L4 stops there.
So a rule that compares that total, such as `basket total b LESS THAN 200`, has a model for a basket with an unanswered price.
The export does not refuse this form and says nothing about it.
The promise in the header of the s(CASP) dump, that an input nobody answered gives no model, does not hold for it.
Negated, the same rule is refused (see above), so this is a gap in the positive form that the refusal does not close.

**A file that compiles here may still refuse to be published as a web API, and `l4 check` will say
so.** An `ASSUME`d predicate — `GIVEN p IS A Person` above ``ASSUME `is authorised` p IS A
BOOLEAN`` — is a rule with an input of its own, and someone has to answer it. Blawx has a place to
put that question: the predicate becomes an `#abducible` the interview asks about. A web request
does not, because it carries JavaScript Object Notation (**"JSON"**), which sends values and not
rules. So since 2026-09-08 an `@export`ed rule that reads one is refused at check time, while
`l4 export blawx` compiles the same file unchanged. If you run `l4 check` on one of the shipped seeds and
see a page of `… is assumed and takes 1 input of its own`, nothing is wrong: that file is a Blawx
encoding, not a web API. To publish it as an API, write its inputs as record fields — every shipped
seed has a record-spelled twin that emits byte-identical s(CASP). See
[ASSUME (deprecated)](../reference/types/ASSUME.md#function-typed-inputs).

## Before you deploy on a stock Blawx instance

Two limits our encodings hit on an unmodified Blawx, both reported upstream. Neither is a defect in
your L4, and hitting one does not mean the export is broken:

- the interview endpoint's assumption-finding can crash on classical negation in the answer tree,
  which our negation-carrying encodings trigger, including the negation of a decision; and
- abductive search gets impractically slow when input predicates are left unpinned — pinning a
  couple of pruning facts is the difference between seconds and minutes.

The test-editor `run/` path is unaffected, which is why demos drive it.

## Where to look

- **Worked examples:** `jl4/examples/blawx/`, including an `imported/` directory that exercises the
  reverse direction and a `not-ok/` directory of deliberate refusals.
- **Design and rulings:** `BLAWX-EXPORT-SPEC.md` under `specs/`, whose R1–R14 cover the mapping.
