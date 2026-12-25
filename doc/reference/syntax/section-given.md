# The section `GIVEN`

A `GIVEN` written under a section heading declares a name **once for the whole
section**, instead of repeating it in every rule's own `GIVEN`.

A rule is told some facts about the case in front of it (its **"inputs"**, the
names listed after `GIVEN`) and works out one answer from them. Where the
`GIVEN` is written decides who the inputs belong to. A `GIVEN` at column 1 lists
the inputs of the one declaration below it — a **"rule GIVEN"**. A `GIVEN`
indented under a section heading declares an input shared by every rule in that
section — a **"section GIVEN"**, which is what this page is about.

That repetition is the normal state of an encoded statute. In the legal corpus
in this repository, roughly half of all `GIVEN` slots repeat a name and kind
of thing already used elsewhere in the same section — the rules of a section
are usually about one thing (an issuer, a will, an applicant), and each one
has to say so again.

```l4
§ `1. Issuer eligibility`
    GIVEN issuer IS AN IssuerProfile

GIVETH A BOOLEAN
`is an Exchange Act reporting company` MEANS
    issuer's `files reports under section 13 or 15(d)`

GIVETH A BOOLEAN
`is disqualified` MEANS
    issuer's `a disqualifying event`
```

Both rules read `issuer`. Neither declares it.

## Where the `GIVEN` goes

**A `GIVEN` belongs to the section when its keyword starts at a column greater
than the section heading's `§`.** The taught spelling is the one above: on the
line after the heading, indented.

A `GIVEN` at column 1 lists the inputs of the next declaration, exactly as it
has always done:

```l4
§ `Rates`

GIVEN amount IS A NUMBER        -- column 1: this is `doubled`'s own input,
GIVETH A NUMBER                 -- not the section's
doubled MEANS amount TIMES 2
```

The heading-line form `§ `Rates` GIVEN amount IS A NUMBER` falls under the same
column rule and L4 accepts it, but it is not the house style:
`prettyLayout` re-emits the indented form (`l4 format` leaves it as written). A
`GIVEN` written _before_ an `AKA` on the heading line is rejected; put the
`AKA` first.

## Which rules can see it

- A section `GIVEN` on a heading covers every definition in every section
  beneath it.
- **The same name declared by two sections declares two different things.** Two
  sections that each declare `foo` are talking about two separate names, each
  read by its own section and its descendants — exactly as two `ASSUME`s or two
  definitions would be. This is the drafting pattern "for the purposes of
  sections 1 and 2, `foo` means apple; for the purposes of sections 3 and 4,
  `foo` means banana":

  ```l4
  § toplevel

  DECLARE Fruit IS ONE OF Apple, Banana

  §§ `1`
      GIVEN foo IS A Fruit
  GIVETH A Fruit
  `reader one` MEANS foo          -- section 1's foo

  §§ `2`
      GIVEN foo IS A Fruit
  GIVETH A Fruit
  `reader two` MEANS foo          -- section 2's foo, a different name

  §§ `5`
  GIVETH A Fruit
  `reader five` MEANS foo         -- error: which foo?
  ```

- A child section that re-declares an ancestor's name takes precedence **inside
  its own subtree**; the ancestor's name is unchanged everywhere else.
- A section `GIVEN` is visible upward and sideways whenever it is the only
  candidate: one declared on `§§ 1` is readable from `§§ 2` if `§§ 2` declares
  none of its own.
- A rule that reaches two same-named section `GIVEN`s at once is an error, and
  the message names both candidates by their declaring section
  (``toplevel.`1`.foo``, ``toplevel.`2`.foo``). Three ways out today:
  **qualify** the use by naming its section (``toplevel.`1`.foo``); **hoist**
  the `GIVEN` to a common ancestor heading if it is one thing; **rename** one of
  them if they are two.

  A fourth way out is to **bridge at the point of use** — `g WITH foo IS foo`,
  meaning "for this use, this section's `foo` is the one the other section
  means". It is written inside a rule whose own section declares `foo`; see
  [One name, one value](#one-name-one-value).

## One name, several types

A section `GIVEN` may bind the same name **more than once, at different types**.
Each occurrence then resolves to whichever of them its context demands — the
same type-directed name resolution that several module-level `ASSUME`s of one
name used to get (`jl4/examples/ok/tdnr.l4` was written that way, and now
carries the section `GIVEN` spelling of the same three declarations).

```l4
§ `Fees`
    GIVEN `late fee` IS A NUMBER
          `late fee` IS A STRING

GIVETH A NUMBER
`fee due` MEANS `late fee` TIMES 2      -- reads the NUMBER one

GIVETH A STRING
`fee label` MEANS `late fee`            -- reads the STRING one
```

This is a drafting idiom to reach for sparingly: a reader who cannot see the
types cannot see which of them a rule means, and a use site whose context settles
nothing is a "multiple definitions" error naming both candidates. It is
deliberately _not_ what [One name, one value](#one-name-one-value) refuses —
that section is about two facts of one name at the **same** kind of thing, where
no context can tell them apart. It is
supported because the `ASSUME`s a section `GIVEN` replaces support it, and a
migration that lost it would silently change which programs compile.

**A hand-written `ASSUME` of a name the heading already binds.** A section that
binds a name on its heading and _also_ writes its own `ASSUME` of that name in
its body type-checks when the two are at different types (L4 resolves names by
type), and the `ASSUME` draws the usual deprecation warning. The printer tells
the hand-written `ASSUME` from the section's own and keeps it, so `l4 batch` and
the REPL rebuild the module with it intact. Write the second binding as another `GIVEN`
parameter on the heading anyway — that is what the warning asks for.

## One name, one value

Two sibling headings may each declare the same name, and that is the point of
"for the purposes of sections 1 and 2 … , and of sections 3 and 4 … " drafting:
each heading's rules read their own. Reading both is fine — each takes its own
`TYPICALLY` value, and the answer is settled.
`TYPICALLY` is deprecated, to be removed; see [Defaults without `TYPICALLY`](../types/defaults-without-typically.md).

What is refused is **saying which** when there are two to choose from. If a
`WITH` supplies a name and the rule it is calling needs two facts of that name,
only one of them can receive the value and the other quietly falls back to its
default:

```
Working out

  `both`

needs more than one section input spelled

  `foo`

and there is no way to say which of them a value is for -- whichever one you
supplied, the other would fall back to its own default.

The inputs are:
  `1`.foo (defined at fruit.l4:17:11-14)
  `2`.foo (defined at fruit.l4:25:11-14)

Hoist them to a common section heading if they are one thing, rename one of
them, or bridge at the call so that only one of them reaches here:

  <the rule that reads the other one> WITH foo IS foo
```

Each candidate is named under the heading that declares it, so you can see at a
glance that they are two different facts rather than one written twice.

There are three ways out, and which is right depends on what you meant:

- **They are the same fact.** Move the `GIVEN` up to a heading that encloses
  both, and there is only one of them.
- **They are different facts.** Rename one. Two things that behave differently
  should not read alike.
- **They are different facts and both names are the ones the law uses.** Bridge
  at the call: write `… (g WITH foo IS foo)` where the rule reaches across.
  The name on the left of `IS` is the called rule's fact and the expression on
  the right is yours, so the call hands your `foo` over as its `foo`, and only
  one of the two is left to reach further.

The reason this matters is a measured one. A rule reading one section's `foo`
directly and another section's through a helper answered **991** when a `WITH`
supplied `foo` — the value reached one of them and the other fell back to its
own `TYPICALLY` default of 99 — and `l4 check` accepted it.

**A published rule is held to more.** A rule marked `@export` is refused if its
facts include two of one name whether or not anything supplies them, because
those facts are published as the list of things a request must send, and a
request cannot carry one name twice. Nothing else is refused for merely reading
two: this is about naming a value, and about publishing.

**Two facts of one name at different kinds of thing are not this.** Those are
the deliberate idiom above — [One name, several types](#one-name-several-types) —
and each use settles which it means by its context. Only same-name, same-kind
facts are refused.

## The dedent hazard

A paste or a hand-edit that pushes a section `GIVEN` back to column 1 turns it
into an input of the declaration below it, silently — which is exactly how an
ordinary rule's inputs are written, so nothing looks wrong.

Where the section's **first** declaration makes **no use of the name** — and
it is a `DECLARE` or an `ASSUME`, where the mistake bites — that is a
check error. The message below is L4's own wording, quoted verbatim:

```
This GIVEN starts at column 1, so it is the signature of the declaration
below it -- and that declaration never uses

  `the rate`

If `the rate` was meant as an input for the whole of

  § S

indent the GIVEN so that it starts past the § of the heading:

  § <heading>
      GIVEN `the rate` IS A <type>
```

The check does not extend to an ordinary rule (`MEANS`, `DECIDE`): a rule that
does not use one of its own inputs is an ordinary thing to write and is
indistinguishable from a dedented section `GIVEN`; five files here do exactly
that today.

A `GIVEN` at column 1 followed by another `§` heading is rejected outright. The
formatter never moves a `GIVEN` across the column boundary, so formatting
cannot introduce the hazard.

## What a section `GIVEN` does

**A section `GIVEN` that nothing supplies behaves as an assumed term, exactly
as an older `ASSUME` did.** An **assumed term** is a name that a rule is told
but that nobody has given a value: that is what an [`ASSUME`](../types/ASSUME.md)
declares, and what a section `GIVEN` without a `TYPICALLY` is until something
supplies it. A rule whose answer depends on one cannot be run to
an answer until the name is supplied; `#EVAL` on such a rule reports

```
I could not continue evaluating, because I needed to know the value of
  `applicable rate`
but it is an assumed term.
```

**Supplying one inside the file works, by name, with `WITH`**: ``#EVAL `the fee` WITH `applicable rate` IS 0.2``
supplies the name to the rule and to everything it relies on, and `#ASSERT`
takes the same form. This is the one thing an `ASSUME` never had; against an
`ASSUME`d name the same line is a check error. A value written _before_ the
`WITH` does not parse: supply every input by name, or none.

**The value you supply is checked against the kind of thing the `GIVEN` line
says it is** — not against whatever that name happens to mean where you are
writing. That matters because a name can mean something else there. A `WHERE`
line, for instance, hides a section `GIVEN` completely (the `TYPICALLY` in this example is deprecated, to be removed):

```l4
§ `Rates`
    GIVEN rate IS A NUMBER TYPICALLY 0.05

GIVETH A NUMBER
scaled MEANS 100 TIMES rate

GIVETH A NUMBER
bad MEANS scaled WITH rate IS rate
    WHERE
        rate MEANS "5 percent"
```

The name on the left of `IS` is the **called rule's** input, and the heading
declares it a number. The expression on the right is read where you wrote it, so
it is the `WHERE` line's piece of text. That is a check error, and the message
names the `GIVEN` line the value has to fit:

```
The input

  rate (defined at fees.l4:2:11-15)

of function

  scaled (defined at fees.l4:5:1-7)

is expected to be of type

  NUMBER

but is here of type

  STRING
```

Until 2026-09-08 the value was checked against the `WHERE` line instead. The file
passed `l4 check` clean and then stopped at run time with _"Internal error …
running bin op with invalid operation / value combination"_ — a type error
escaping the type checker dressed as a request to report a bug. Reported upstream
as [smucclaw/l4-ide#956](https://github.com/smucclaw/l4-ide/issues/956).

**One case is not checked, and it is worth knowing which.** If **two** headings
declare the same name, the value is checked the older way, against what the name
means where you wrote it. Which of the two a value actually reaches is decided
by what the called rule reads, and that is not known until the whole file has
been read — too late for this check. So with two same-named facts of different
kinds, a value of the wrong kind can still get through to run time. Prefer one
name per fact where you can; where you cannot, the safe habit is to supply a
value whose kind is unmistakable rather than another name.

What else works:

- **The list of facts a published rule asks for.** A name that an `@export`ed
  rule reads — directly or through anything it relies on — becomes a request
  input, carrying its `@desc` if it has one and its `TYPICALLY` value as the
  JavaScript Object Notation (JSON) Schema `default`. A name with a
  `TYPICALLY` value is optional, and so is one whose type is a `MAYBE`, which
  a request may leave out to mean `NOTHING`; any other name is `required`.
- **`l4 batch` and `jl4-service`**, which supply the names a rule reads from the
  request the same way they supply a read `ASSUME`, and fill in a name's
  `TYPICALLY` value when the request leaves it out (see
  [TYPICALLY](../types/TYPICALLY.md#at-the-boundary-l4-batch-and-the-decision-service)).
  `l4 batch` hands the name to the rules by name, as `#EVAL` does, so an inner
  `WITH` that overrides it works. Two limits: a name
  whose every read is overridden is still read from the case, which has to give
  it a value of the right kind or leave it out, and two section `GIVEN`s of one
  name, one in a section and one in a section inside it, that a single rule
  reaches are refused by `l4 batch` where `#EVAL` answers. Both are described on
  [the `l4` command-line page](../../tutorials/getting-started/l4-cli.md).
- **Every export backend** — Decision Model and Notation (DMN), Business Process
  Model and Notation (BPMN), docassemble, Catala, OpenFisca, Blawx and the
  Multi-Level Intermediate Representation (MLIR) — treats a section `GIVEN` as
  it treats an `ASSUME` term. For Catala, that sameness is a limit and not a
  convenience; the next paragraph says what it costs.
- **Diagnostics and hover**, which point at the `GIVEN` line under the heading
  (a "defined at" note names that line, and hovering the name shows the kind
  of thing it stands for). Go-to-definition and find-references have not been
  exercised on a section `GIVEN`.

**What Catala makes of one, measured 2026-09-07.** The backends compile the
module as you wrote it, not the rewritten one in which the section's `GIVEN` has
become an ordinary input of every rule beneath the heading. So `l4 export catala` meets
a section `GIVEN` as an `ASSUME` term — and it will only read an `ASSUME` term
inside a rule marked `@export`. A plain helper that reads one is refused, the
command exits 1, and no file is written:

```
l4 export catala: cannot compile these decisions to Catala:
  - in `the rank of the teacher`: ASSUMEd input `the teacher` is only readable
    inside an @export decision's scope (where it becomes a scope `input`); pass
    it to this helper as a parameter instead (pay.l4:10:5-18)
```

Marking that helper `@export` as well does lift the refusal, and what comes out
is right: the name becomes an `input` on every scope, and a caller threads its
own copy through (`output of TheRankOfTheTeacher with { -- the_teacher: the_teacher }`).
The price is that every rule which reads the section `GIVEN` has to be published
as its own Catala scope rather than kept as a helper — a heading with ten rules
under it publishes ten scopes. Weigh that against writing the input as an
ordinary rule `GIVEN` on each rule, which is what a Catala deliverable wants
today.

**One condition on that, and it is all-or-nothing.** An `@export`ed rule is
published as a Catala _scope_, and Catala allows a scope to be called only from
inside another scope. So if an `@export`ed rule is called by one that is **not**
exported, the call would come out inside a plain top-level definition, which
Catala rejects. `l4 export catala` refuses that up front rather than writing a file the
next tool will throw out — it exits 1, names the rule and the rule that calls
it, and tells you what to do:

```
l4 export catala: cannot compile these decisions to Catala:
  - in `the middle`: `Chain.the base` is @export'd, so it compiles to a Catala
    scope — and Catala allows a scope call only from inside another scope. This
    caller is not @export'd, so it compiles to a toplevel definition, and the
    call would land outside any scope (`catala typecheck` rejects that with
    "Scope calls are not allowed outside of a scope"). Mark this caller @export
    too — every rule along the chain has to be exported, not just the one being
    called — or inline `Chain.the base` here (R1, §8.1).
    (export-chain-broken.l4:28:22-39)
```

(Wrapped here to fit the page; it is one line in a terminal. The fixture is
`jl4/examples/catala/not-ok/export-chain-broken.l4`, so you can reproduce it.)

**It is the rule in the middle, not the number of exports.** Remove that
un-exported rule — export it too, inline the rule it calls into it, or fold it
into its own caller — and the same module with the same two `@export`s compiles
and typechecks. A module may export
as many rules as it likes; what it may not do is route a call between two of them
through one that is not exported. If you are here because of a section `GIVEN`
the condition costs you little, since every rule that reads the section `GIVEN` has to be
exported anyway; if you are applying `@export` to an ordinary helper, it is the
whole story.

Until 2026-09-08 there was no refusal: `l4 export catala` exited 0, printed nothing,
and wrote a file `catala typecheck` then rejected — so the failure found you one
tool later, with nothing pointing back at the rule that caused it. If you are
reading an older note that says the export "is not composable", that is what it
was describing, and it was too strong: the composition works, provided every rung
is exported. Reported upstream as
[smucclaw/l4-ide#958](https://github.com/smucclaw/l4-ide/issues/958); the worked
example is `jl4/examples/catala/export-chain.l4`, with the two refused shapes
beside it under `not-ok/`.

The restriction is ours, not Catala's, and it is ruled to go away:
`specs/todo/IMPLICIT-PROPS-DESIGN.md` §11.10 (ruling **R10**, ruled 2026-09-04)
moves the backends onto the rewritten module, where the name is an ordinary input
and nothing needs refusing. It is not yet built.

A name with no kind of thing after it (`GIVEN a`) is accepted and behaves as
`ASSUME a` does. A name declared `IS A TYPE` stands for a kind of thing the
model treats as opaque, declared for the section on the same visibility rules
as any other section `GIVEN`, exactly as `ASSUME a IS A TYPE` does at module
level; prefer `DECLARE` for that.

### Which shape of encoding this is for

A section `GIVEN` is at its best in an encoding that lives in **one file**: a
statute, or a Part of one, where the rules that share an input are written
together under the heading that introduces it.

It is worth saying plainly that this is the opposite of where the temptation is
strongest. The repetition a section `GIVEN` removes grows with the size of the
encoding — and a large encoding is exactly the one likely to have been split
into a domain module, several subject modules and a file of test cases. Both of
the limits below then bite at once: a rule in another module cannot be given a value for the
section `GIVEN` by name, and the Catala route out of the export refusal needs the whole
call chain exported, which a chain that spans modules cannot be. Neither is
about how many rules share the input; both are about where the callers live.

So: count the callers before hoisting a repeated `GIVEN` under a heading, not
the repetitions. If every caller is in the same file, this construct is for you.
If the assertions live in a case file that imports the rules, they will not
reach, and the repeated rule `GIVEN` is still the right encoding today.

### Across an `IMPORT`

A **value** for a section `GIVEN` does not reach across an `IMPORT`, and the
same is true of `ASSUME`. The **name** does: `IMPORT` brings it in like any
other, and a rule that merely reads it answers with the imported file's own
`TYPICALLY` value. It is the supplying that stops at the boundary.

Suppose module `B` imports module `A`, `A` declares a section `GIVEN` called
`gst rate`, and one of `A`'s own rules reads it.

**Calling that rule from `B` is fine.** `A`'s rule takes its own `TYPICALLY`
value, or stops as an assumed term if it has none, exactly as it would inside
`A`. Nothing is lost and nothing is quiet. Writing `WITH gst rate IS …` in `B`
is refused, because the name is not one `B` may supply.

**Publishing a rule in `B` that reaches it is refused.** A rule marked `@export`
is a rule other software sends facts to, and `gst rate` is a fact that cannot
get there. So `l4 check` — and `l4 batch`, which runs the same check first —
rejects the module and says why. "Reaches" is meant broadly, and each of these
counts: calling `A`'s rule directly, calling something in `B` that calls it,
naming `gst rate` itself in the exported rule, and calling a rule in a **third**
module `C` that imports `A` — a fact two `IMPORT`s away is no more suppliable
than one.

```
This @export

  `cost of`

reaches

  `Rates.scaled by the rate`

which is in an imported module and involves a section input -- it either is
one, or it reads one.

Section inputs do not cross an IMPORT: such an input would not appear in this
export's schema, a value sent under its name would be accepted and then
ignored, and there is no way to deliver one to the imported module at all. So
a request that validates here can still fail when it runs, which is why this
is refused rather than answered.

Give the imported rule an ordinary GIVEN parameter instead of a section GIVEN,
or move what this export needs into this module.
```

**Why a refusal and not a quiet answer.** Before 2026-09-08 this shape was
accepted, and it went wrong in the worst order — the reassuring step came first:

- `l4 batch B.l4 --inputs row.json --validate-only` answered
  `{"errors":[],"status":"valid"}`. The list of facts an exported rule asks for
  is collected from `B` alone; it does not follow the `IMPORT` into `A`, so it
  never learned that `gst rate` was wanted.
- Running the very same row then stopped with _"I could not continue evaluating,
  because I needed to know the value of `gst rate` but it is an assumed term."_
  Adding `"gst rate"` to the row did **not** help: the value was accepted into
  the row and then ignored, because the way `l4 batch` supplied a value then was
  by rewriting the module it was handed, and it cannot rewrite a module that
  module merely imports.

So the answer to _"is this request valid?"_ was yes for a request that could
never be answered. That is why the first repair is the refusal rather than a
wider search: teaching the collector to follow the `IMPORT` on its own would
have turned a false yes into a fact demanded of the sender and then silently
dropped, which is worse. Following the `IMPORT` **and** delivering the value is
the ruled end state and is separate, later work.

**The two ways out**, in the order to try them:

- Give the imported rule an ordinary rule `GIVEN` for that fact instead of a
  section `GIVEN`, and let its callers pass it. Ordinary inputs cross an
  `IMPORT` perfectly well, and this is the encoding the "count the callers"
  advice above points at.
- Or move what the export needs into the exporting module, so nothing has to
  cross.

The refusal is deliberately limited to `@export`. An ordinary call of an
imported rule that reads a section `GIVEN` is untouched, which is what
`jl4/examples/ok/section-given-import-call.l4` pins.

Recorded as a defect in `specs/todo/OPEN-FINDINGS-2026-09-05.md` as **OF-7**
(and listed in `specs/todo/PROPS-REDTEAM-2026-09-03.md` §7); the ordering of the
repair — refusal first, wider search second — is ruled in
`specs/todo/IMPLICIT-PROPS-DESIGN.md` §11.19.

## Example

[section-given-example.l4](section-given-example.l4)

## See also

- [`ASSUME` (deprecated)](../types/ASSUME.md) — the older spelling of the same idea, at module level, and where each of its jobs went
- [`GIVEN`](../functions/GIVEN.md) — the inputs of one rule
- [Field opening](field-opening.md) — a record-typed section `GIVEN` puts its fields in scope by bare name for every rule under the heading
- [Section markers (§)](README.md#sections)
- [Sections](sections.md) — the full visibility rule for nested and sibling sections, qualified names, and the ambiguity error
