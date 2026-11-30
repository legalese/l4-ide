# Red team `teach`: the reader, the learner and the legal-drafting analogy

Reviewer id `teach`, 2026-11-30.
Proposal read: `specs/todo/SECTION-GIVEN-FACTORING-PROPOSAL.md` in the worktree `/Volumes/transcend/src/l4wt/section-given-factoring` (`origin/unstable` at `5854b575c`).
Every probe ran on the snapshot binary `redteam/l4-snapshot` with `JL4_LIBRARY_PATH` unset; probe files and their full output are in `redteam/teach/` (`p*.l4`, `p*.l4.out`).
The proposal is not built, so every answer attributed to it below is my reading of its rules, and the rule is quoted.
Paths without a leading `/` are relative to the worktree.

## 1. Verdict

**WEAKENS.**
Layer 1 is a real teaching gain: it replaces two mental models (an input that the chain of rules discovers, and a module-level name that is visible sideways and stops at `IMPORT`) with one, and it deletes nine of the rules that make the construct hard to explain today.
But layer 2 as written fills by spelling, which silently joins two headings' same-named facts that the tutorial teaches are different facts, and under F1 reopened it takes values from places a printed page does not show.
The cheapest repair keeps the teaching gain: fill only from the same heading's declaration, and make a same-spelled near miss an error rather than a fall-through to `TYPICALLY`.

## 2. Findings, most severe first

### teach-1 (serious, silent): layer 2 joins two headings' same-named facts, and R3's witness answers again

**Claim.**
§3.1 says "two sibling sections that declare the same name declare two inputs (R3, unchanged)".
§3.2 says a missing keyword-only input "is filled, at check time, from a name in scope at the use with the same name and the same type", and F1-as-ruled lists the source as "only a section input of the caller".
The text does not say whether a caller's section input fills a same-named input that a _different_ heading declared, so there are two readings, and both turn a program refused today into an answer with exit 0.

**Witness** (`teach/p8d-with.l4`, `p8a-defaults.l4`, `p8b-export.l4`, `p8c-nodefault.l4`, one directive per file; `p8c` drops both defaults): a contract whose §§ 1 and §§ 2 each declare `p`, the Bribery-Act letter reuse the tutorial teaches as legitimate.

```l4
§§ `1. The buyer's duties`
    GIVEN p IS A NUMBER TYPICALLY 7
GIVETH A NUMBER
`buyer's share` MEANS p TIMES 10

§§ `2. The seller's duties`
    GIVEN p IS A NUMBER TYPICALLY 99
GIVETH A NUMBER
`seller's total` MEANS p PLUS `buyer's share`
```

| site                                   | today (measured)                       | reading A: fill by spelling                      | reading B: fill only from the same declaration   |
| -------------------------------------- | -------------------------------------- | ------------------------------------------------ | ------------------------------------------------ |
| ``#EVAL `seller's total` WITH p IS 1`` | `check/ambiguous-root-binders`, exit 1 | 11 (seller's `p` handed to buyer's rule)         | 71 (buyer's `p` falls to its default, 7)         |
| `` #EVAL `seller's total` ``           | 169, exit 0 (each `p` its own default) | 1089 (99 + 99×10)                                | 169                                              |
| `@export` on `seller's total`          | `check/ambiguous-root-binders`, exit 1 | accepted, one input `p`; the buyer's never asked | accepted, one input `p`; the buyer's never asked |
| no defaults, `#EVAL` with no `WITH`    | stuck naming `p` twice, exit 1         | check error at the `#EVAL` (loud)                | check error inside `seller's total` (loud)       |

The two rows refused today become answers with exit 0 under either reading, and the defaults row changes its answer under reading A; only the no-default row stays loud.
Reading B reproduces the shape of R3's own witness (`IMPLICIT-PROPS-DESIGN.md` §11.4: one value supplied, the other same-named input falling to its default, `l4 check` accepting it), which the per-root check `AmbiguousRootBinders` was built to refuse; reading A replaces it with a join of the two facts.

**What it does to the teaching.**
The tutorial's Step 6 says of the Bribery Act's two `P`s that "Neither rule reaches the other section's `p`" (`doc/tutorials/section-given/what-a-section-needs-to-know.md:446`), and of two sections' fees that "neither could have got the other" (`:466`).
Under reading A that stays true of reading and becomes false of calling: the moment one section's rule uses the other's, one `P` is handed over as the other.
`doc/reference/syntax/section-given.md:61-66` ("Two sections that each declare `foo` are talking about two separate names") becomes true of declarations and false of values.

**The statute does not work this way.**
Bribery Act 2010 s 1(1) introduces "A person (“P”)" and s 6(1) introduces "A person (“P”) who bribes a foreign public official (“F”)": one letter, two referents, and no link between them.
Where the Act does reuse letters for the same referent across sections it says so in words: s 8(1), "For the purposes of section 7, a person (“A”) is associated with C if …".
Where one section relies on another with a different letter it maps the role explicitly: s 7(3), "For the purposes of this section, A bribes another person if, and only if, A— (a) is, or would be, guilty of an offence under section 1 or 6".
(Read 2026-11-30 from legislation.gov.uk text via the Legal Data Hunter source `UK/LexAPI`, ids `UK_LEX_ukpga_2010_23#sec=1`, `#sec=6`, `#sec=7`, `#sec=8`.)
So the drafting practice is: a shared referent within a stated scope ("for the purposes of section 7"), and an explicit mapping across scopes; never a join by coincidence of letter.

**Cheapest repair.**
Fill only from the same declaration (reading B), which is the heading-scoped sharing that s 8(1)'s words describe; and when the call's scope holds a same-spelled, same-typed name that is _not_ a valid source, make the call a check error naming both declarations ("`buyer's share` takes section 1's `p`; this rule has section 2's `p`; say which with `WITH p IS …`") instead of falling through to `TYPICALLY`.
With both, every row above is loud, as today.

**Cost of the repair, measured where I could.**
It is stricter than today for one shape.
In `teach/p6-bridge.l4` a rule under §§ 7, which declares its own `the fee`, calls §§ 2's rule without a bridge; today ``#EVAL `the refund (no bridge)` WITH `the fee` IS 100`` answers 50, because the root's `WITH` reaches §§ 2's `the fee` by spelling, and with no `WITH` `teach/p7-bridge-typ.l4` answers 20 from §§ 2's default.
Under the repair both become check errors until the call is bridged (`` WITH `the fee` IS `the fee` ``) or the fee hoisted to `§ Fees`; under reading A, p6 answers 50 as today, which is an attack reading A survives (§7).
It also forgoes what F1 reopened would buy for the 195 of 312 cross-section calls whose caller has a same-named `GIVEN` (`PROPS-REDTEAM-2026-09-03.md` §2.3, measured 2026-09-04, before the sweep to section `GIVEN`s).
Under F1 reopened they work unedited; under reading A they work once the caller's fact becomes a heading fact; under the repair each needs a `WITH` or a hoist.
That is more than R2 as ruled cost, because today's discharge let the value flow from the root once the caller dropped its own `GIVEN` (`PROPS-REDTEAM-2026-09-03.md` §2.3), and "No upward inference" (§3.2) removes that route under every reading.
The remedy for both is the one the docs already teach, hoist the shared fact to a heading over both (tutorial `:515-517`), and for the Bribery Act's own shape (s 7 relying on s 1 under another letter) a `WITH` is needed under every reading.

### teach-2 (serious, silent): layer 1 alone falls through to `TYPICALLY`, and landing layer 2 later changes the same program's answer

**Claim.**
§3.3: "Layer 1 without layer 2 is a declaration shorthand: every call between rules of the section then has to write `WITH issuer IS issuer` … it is honest and it works", and §9 leaves open "whether layer 1 lands before layer 2 (it can, §3.3)".
By U1 as ruled, "a section input flows, or takes its default, at either kind of call" (`TYPICALLY-ONE-BEHAVIOUR-SPEC.md:350`).
Under layer 1 nothing flows, so a call that leaves a defaulted section input out takes the default even when the caller holds the same fact.
The proposal does not say layer 1 suspends that.

**Witness** (my reading): in `teach/p8d-with.l4`, ``#EVAL `seller's total` WITH p IS 1`` gives 71 under layer 1 alone, then 11 when layer 2 lands under reading A, with no edit to the file and exit 0 both times.
The same holds inside one heading for any rule that forgets one `WITH`: the inner call silently uses the default, and the parity twin of §8.3 cannot see it, because the twin writes "every call supplied with `WITH`".

**What it does to the teaching.**
§3.3's "Each can be specified, built, taught and tested alone" is true of building and false of meaning: the lesson for layer 1 ("an input you do not hand on takes its usual value") has to be untaught when layer 2 arrives ("an input you do not hand on is first filled from scope", F7).

**Cheapest repair.**
In layer 1, a call that omits a keyword-only input while a same-named, same-typed name is in scope at the call is a check error, whatever the `TYPICALLY`.
Then layer 2 only ever turns errors into answers, never one answer into another.

### teach-3 (serious, silent): under F1 reopened, the value's source is often nowhere a printed page shows it

**Claim.**
F1 reopened makes the source "any name lexically in scope at the use: the caller's own `GIVEN`s, its section inputs, a `WHERE`/`LET` local, a lambda or quantifier binder, a field opened from a record input" (§3.2).
The mitigations are "show every fill in the IDE and the trace" and two warnings (§5).

**Witnesses.** Today's answers are measured; the proposal's are my readings of the rule just quoted.

```l4
§ `Fees`
    GIVEN `the fee` IS A NUMBER

GIVETH A NUMBER
`the application fee payable` MEANS `the fee`

GIVETH A NUMBER
`the refund` MEANS `the application fee payable` TIMES 0.5

GIVETH A NUMBER
`the net refund` MEANS `the refund` MINUS `the fee`
    WHERE `the fee` MEANS 10          -- an administration fee, named carelessly

#EVAL `the net refund` WITH `the fee` IS 100
```

- `teach/p11-where.l4`, the program above: today 40 (the refund is half of 100, less the 10), exit 0, because a `WHERE` never supplies (R9, `IMPLICIT-PROPS-DESIGN.md` §11.13).
  Under F1 reopened the `WHERE` line, written _below_ the call, fills `the refund`'s `the fee`, so the refund is half the administration fee and the answer is −5, exit 0.
- `teach/p12-let.l4`, `` LET `the fee` = 10 IN `the refund` `` in a rule under the same heading: today 50, exit 0; under F1 reopened, 5.
  This reverses the sentence a learner reads on `doc/reference/functions/WITH.md:89-91` ("`LET` does not do this: a `LET` binds a name for the expression it encloses and never reaches inside a definition that expression calls").
  (R9 also says "a `LET` shadowing a name in scope stays an error"; on the snapshot this `LET` shadows the heading's `the fee` and is accepted.)
- `teach/p13-let-outside.l4`, the same `LET` in a rule under another heading: today 50, so the `LET` the author wrote is silently ignored; under F1 reopened, 5, which is probably what the author meant.
  That is a silent hazard today that F1 reopened would fix, and it counts for F1 reopened; under F1 as ruled, or reading B, it becomes a check error, which also fixes it.
- R9's witness, "no existing program changes meaning (`LET` appears 127 times …)", has to be re-measured for same-name, same-type overlaps before F1 reopens; I did not count them.
- A rule with `GIVEN offering IS AN Offering`, whose record has a field `issuer`, calling `` `is disqualified` `` from another heading: the opened field fills the call, so the issuer comes from a field the rule never names, through an argument the rule never writes: two steps of inference with no word on the page.
  The proposal does not say what happens when two record inputs both open `issuer`; for a bare read that is an error (`doc/reference/syntax/field-opening.md:104-122`), for a fill it is unspecified.

**Is the IDE enough?**
No, for these fills, because L4 is also read where no language server runs: pull-request diffs and file views on GitHub, the docs site's code blocks, printed source, `l4 render` documents and `l4 nlg` sentences, and the agents that write and review L4 from plain text with the `writing-l4-rules` skill.
For layer 1 the printed page is enough: the heading's `GIVEN` is in the text, and `l4 render` already opens each section with its inputs under "The following are taken as given:" (commit `296a3e2f1`), which is the form of a statute's interpretation section.
For a fill inside one heading it is also enough, because that block already names the one fact there is.
For any fill across headings, or from a local, a binder or an opened field, nothing on the printed page says which name was handed on.
The project's own prior art says this is the dangerous axis: `PROPS-SCOPE-HANDOFF.md:122-123` calls accidental capture "the killer", and `:129-131` records that the historical answer is "make it visually distinct".

**Cheapest repair.**
Restrict implicit fills to those the printed page already explains (teach-1's reading B), so that every other hand-over is a written `WITH`.
If cross-heading fills are kept, give them a printed form, as the `TYPICALLY` work already does for a checker-added default: the printer omits a `DefaultFill` and `l4 render` marks it "by default" (`TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2, O5); a fill would need the same, plus a formatter option that writes the `WITH` into the source.

### teach-4 (serious, loud): layer 1 is §-subtree scoping, which §5 item 2 rejected, and its witness still holds

**Claim.**
§3.1: a section `GIVEN` reaches "every value definition in the section and below".
That drops today's "visible upward and sideways whenever it is the only candidate" (`doc/reference/syntax/section-given.md:90-92`).
`PROPS-REDTEAM-2026-09-03.md` §5 item 2 rejected "§-subtree scoping" because "Statutes declare reach by words and put interpretation sections as siblings, often last", and 9 of 39 unique legal declarations went dark under it (2026-09-03).

**Witness, re-measured 2026-11-30.**
`jl4/examples/legal/british-citizen-act.l4:3-9` declares six section inputs under `§§ Assumptions`; they are read in its sibling headings (`:103` `§§ Expanded version`, reading `mother of` and `father of` at `:117-122`).
`jl4/examples/legal/promissory-note.l4:226` declares `NaN` under `§§ Type Definitions`; it is read at `:300`, under the sibling `§§ Useful Functions` (`:277`).
(§5 item 2's ":15 and :302" for this file is stale; only `:300` reads it now.)
Under layer 1 these rules lose the input and the files stop checking: loud, but two of the five `legal/` files the §8 parity bar names.
The statute pattern is real: British Nationality Act 1981 s 50(1) opens "In this Act, unless the context otherwise requires—", and it is section 50, not a heading over the Act (read via `UK/LexAPI`, `UK_LEX_ukpga_1981_61#sec=50`).

**What it does to the teaching.**
It removes a rule the tutorial already tells learners not to lean on (`what-a-section-needs-to-know.md:193`, `:519`), which is a gain.
It costs fidelity: the encoder has to move the Act's interpretation section from where the Act puts it to the title heading, so a lawyer comparing the encoding with the Act finds the definitions somewhere else.

**Cheapest repair.**
Teach the hoist, which the tutorial already does (`:515-517`), and migrate the two files.
If fidelity to the Act's layout matters, the reach-by-words spelling reserved in `PROPS-REDTEAM-2026-09-03.md` §2.1 ("the drafter's `IN THIS SECTION x IS A T` stays noted as the reach-by-words spelling") would let a `GIVEN` under `§§ 50. Interpretation` say which heading it is for, which is what s 50's "In this Act" and the Bribery Act's s 8(1) "For the purposes of section 7" do.

### teach-5 (serious, loud): "means exactly what this means" is not a sentence a learner can act on

**Claim.**
§3.1 says the factored form "means exactly what this means" and shows each rule with its own `GIVEN issuer`, annotated `-- keyword-only: see "Position"`.
There is no way to write a keyword-only rule `GIVEN`; F2's marker is "yet to be chosen".
So the expansion a learner would type is an ordinary positional `GIVEN`, and that program is different.

**Witness.**
`teach/p2-expanded.l4`, the proposal's expansion typed literally, fails today with `check/type-mismatch`: "The input of NOT is expected to be of type BOOLEAN but is here of type FUNCTION FROM IssuerProfile TO BOOLEAN" (exit 1).
Under the proposal it still fails, because F2 says "An ordinary positional `GIVEN` is never filled".
The writable equivalent is the §8.3 twin, an ordinary `GIVEN` plus `WITH issuer IS issuer` at every call (`teach/p10-twin.l4`, TRUE, the same answer as the factored `p1-factored.l4`).
So what "exactly" can honestly mean is "gives the same answers as the version with the `GIVEN` on every rule and a `WITH` at every call", which is a weaker and longer sentence than the one the proposal teaches.
Under F1 as ruled it is weaker still: the sources are defined by where an input was declared ("only a section input of the caller"), so even with a marker the hand-written copy would not fill where the factored one does.

**This is the owner's "the end or at the beginning?" question** (Meng, 2026-11-30, in the parent session: "we need to be clear in teaching materials about the positionality: the end or at the beginning?").
The honest answer under the proposal is "neither, a heading's fact has no position", and it holds until a learner un-hoists by hand: then they must pick a place in the rule's `GIVEN` list, and every positional call of that rule changes arity.
That failure is loud (an arity or type error, as `p2` shows), so it is a teaching cost, not a hazard.

**The algebra framing is exactly true in only one combination**: F1 reopened (so a hand-written `GIVEN` fills as a heading's does) plus either F2's marker or the named-only variant (so the hand-written copy has no position).
In every other combination the true framing is the statute's: "one fact, declared once for the heading, which every rule under the heading shares".

**Cheapest repair.**
Teach layer 1 with the statute framing, not the textual expansion, unless F8 is taken.

### teach-6 (serious, loud or silent by ruling): F4 decides whether the tutorial's form story survives

**Claim.**
The tutorial's central promise in Step 5 is that the published form asks for exactly what the question uses: "every box is a fact the chain of rules reaches" (`:378`), "Nothing else is required, because nothing else is reached" (`:301`), "Two boxes on one, six on the other, and no box on both" (`:403`).
The proposal retires the chain ("No upward inference … retires the read-set `R(f)` as a semantic notion", §3.2) and leaves unread inputs to F4.

**What each F4 answer teaches.**

- Demanded: the form asks a member of the public for every fact under the heading, including facts the answer never uses.
  A lawyer reads a box as legally relevant.
- Optional: the form shows boxes that change nothing.
- Dropped: each rule takes the heading facts it uses, directly or through rules under the same heading.
  That is Coq's section discharge as I understand it (a definition is generalised over the section variables it depends on; I did not run Coq).
  It brings back a read-set, bounded by the heading.

**Recommendation:** dropped; the read-set is then a fact computed within one heading, which is far easier to explain than today's chain across the file.

### teach-7 (minor, loud): R1's no-mixing rule makes the proposal's routine override a full rewrite

**Claim.**
§3.4 teaches the override as `` `is disqualified` WITH issuer IS `the intermediary's affiliate` ``.
For a rule that also has its own inputs, R1 forces the whole call to be named: `doc/reference/functions/WITH.md:99-101` ("a site that names a section `GIVEN` must also name every one of the rule's own inputs"); `teach/p4-mixed.l4` shows ``#EVAL bump 3 WITH `the rate` IS 5`` is `parse/unexpected-WITH`.
Today that is rare; under the proposal every rule under a heading has keyword-only inputs, so "say which issuer" on a call with any positional input means rewriting the call.

**Witness of the ruling to revisit.**
§5 item 7 rejected the mixed grammar because it was "Never parsed, never live"; the proposal makes it the shape people will want, so that witness no longer holds.
Python (`def f(x, *, k)` called as `f(1, k=2)`), OCaml labelled arguments (`f 1 ~k:2`) and Swift argument labels all mix positional and named arguments in one call.

**Cheapest repair.**
Amend R1 to allow `f x WITH k IS v` when every `k` is keyword-only; the teaching line becomes "a rule's own facts by position, a heading's facts by name".
Under F8 the question does not arise.

### teach-8 (serious under F8): named-only plus filling makes every prelude input a sink

**Claim.**
§3.5: under the named-only variant "every input is a sink, because every input is keyword-only", and only "Operators (`PLUS`, `AND`, comparisons) stay positional".

**Witness.**
The prelude names its inputs generically: `map f list` (`jl4-core/libraries/prelude.l4:93-99`), `sum list` (`:265-268`), `max x y` (`:301-305`).
Under F8 with F1 reopened, a rule with a local `list` of numbers in scope that writes `sum` gets the sum of that local, and `max` with `x` and `y` in scope is a number; under F6's first reading ("a use of a rule fills what it can from scope and is a value of whatever is left unfilled") a bare function name silently becomes a call.
F3's type match narrows this but does not stop it, because these names are used at the types the prelude declares.

**Cheapest repair.**
Take F8 with teach-1's reading B (fill only from a heading's declaration), and keep mixfix as the labelled positional form (`CLAUDE.md` §3.2.2, the proposal's own Smalltalk comparison).

### teach-9 (minor, silent): F5's "same input" contradicts the reader evidence's own program

**Claim.**
The only reader evidence the specs record on this question is S10(a), where "both beginner raters read it that way cold": a restated `GIVEN issuer` is the same issuer (`PROPS-REDTEAM-2026-09-03.md:270`).
S10(a) writes the restated input in the head and calls it by position: `` `this issuer is a reporting company` issuer MEANS … `` and `` #EVAL `this issuer is a reporting company` `a reporting issuer` `` (`:260`, `:263`).
If F5 makes the restatement "the same input", that input is keyword-only, so the head lists as positional an input that cannot be given by position, and the `#EVAL` the raters read becomes an arity error.
More generally, a rule's `GIVEN` list would then hold inputs whose calling convention is decided by a heading somewhere above, which nothing on the rule's own lines shows.

**Recommendation.**
Keep R2's restatement error while positional calling exists; its message (`teach/p3-restate.l4`, `check/restated-section-binder`: "Delete it: the section's value flows into this definition on its own") already teaches the right reading, and after the deletion the raters get the answer they expected.

### teach-10 (minor, silent): F3's "name and type" may pick a binding the reader's eye did not

**Claim.**
F3 proposes matching "by name and type".
If that means "the nearest binding of that name whose type fits", a nearer binding of the wrong type is skipped and a farther one used.
The docs' own example is such a case: a `WHERE` line binding `rate` to a string hides a numeric section `rate` (`doc/reference/syntax/section-given.md:268-279`); the reader of the body reads `rate` as the string.

**Repair.**
Fill from the nearest binding of the name, the one the reader resolves; type-check it; on a mismatch report an error, and do not fall through to a farther binding or to `TYPICALLY`.

### teach-11 (minor): what the proposal does not say, and a learner will ask

- `GIVEN a` with no type, and `GIVEN T IS A TYPE` under a heading (`section-given.md:419-423`): factored into every rule, an untyped input and a type input change every rule's type.
- One name at two types under one heading (`section-given.md:105-132`): factoring gives each rule two inputs of one name; a `WITH` and a fill must choose by type.
- A child heading that redeclares a name: does a rule under it still hold the shadowed outer input, so that `` `Part 7`.`the rate` `` (`doc/reference/syntax/sections.md:291-315`) still works?
- Field opening: if a factored input is "simply one of the caller's own inputs", rungs 3 and 5 of `field-opening.md:138-150` merge, and the silent win of an own input's field over a section input's (`:154-156`) becomes a collision error; under F1 as ruled the provenance has to be kept, and they do not merge.
- A directive under a heading: the heading's facts are not in scope there ("not directives", §3.1), which contradicts the reflex a learner has from reading a statute top to bottom; it needs one sentence in the tutorial.

### teach-12 (minor): pages that become false

Not defects of the design, but the migration of what learners read: `sections.md:136` and `:289` ("all four columns behave alike", "There is no separate rule to learn") and six rows of its table's section `GIVEN` column, which become "not visible"; `what-a-section-needs-to-know.md:193`, `:263`, `:301`, `:403` (by F4), `:446`, `:466` (by F1); `WITH.md:57-75` (a `WITH` reaching the callee's callees) and `:89-91` (by F1); `section-given.md:425-528` (the `IMPORT` and "count the callers" material, deleted).

### teach-13 (minor, loud): a `WITH` no longer reaches a fact two headings away

`teach/p5-cross.l4` is the example of `PROPS-REDTEAM-2026-09-03.md` §2.2: `f` under § 1 reads `alpha` and calls `g` under § 2, which reads `beta`; today `#EVAL f WITH alpha IS 1, beta IS 2` answers 5.
Under every reading of the proposal `f` has no input `beta` ("No upward inference", §3.2), so the `#EVAL` is an error and so is the call of `g` inside `f`.
That is loud, and it is the direct consequence of the design; the teaching to replace is `WITH.md:58-62` ("supplying it at `quadrupled` reaches `doubled` too") wherever the two rules sit under different headings.

## 3. The rules a learner holds, today and under each variant

### 3.1 The ledger

Today's rules, from the pages a learner reads, with my tag for each variant.
K = kept as is, C = kept but changed, D = deleted, S = the proposal is silent (a finding), – = not applicable.
Columns: L1 = layer 1 alone; L2r = layer 2, F1 as ruled; L2o = layer 2, F1 reopened; NO = named-only (§3.5) with both layers and F1 reopened, as §3.5 frames it.

| #   | rule today                                                                                          | where                                                  | L1  | L2r | L2o | NO  |
| --- | --------------------------------------------------------------------------------------------------- | ------------------------------------------------------ | --- | --- | --- | --- |
| T1  | indented past `§` = the section's; column 1 = the next declaration's                                | `section-given.md:36-49`; tutorial `:199-204`          | K   | K   | K   | K   |
| T2  | heading-line form accepted, not house style; `GIVEN` before `AKA` rejected                          | `section-given.md:51-55`                               | K   | K   | K   | K   |
| T3  | dedent: loud above `DECLARE`/`ASSUME`, silent above a rule                                          | `section-given.md:207-236`; tutorial `:237-253`        | K   | K   | K   | K   |
| T4  | a column-1 `GIVEN` followed by `§` is rejected                                                      | `section-given.md:238`                                 | K   | K   | K   | K   |
| T5  | `GIVEN a` untyped acts as `ASSUME a`; `IS A TYPE` is opaque                                         | `section-given.md:419-423`                             | S   | S   | S   | S   |
| T6  | one name at several types, chosen by context                                                        | `section-given.md:105-132`                             | S   | S   | S   | S   |
| T7  | a hand-written `ASSUME` of a heading name, at another type                                          | `section-given.md:134-140`                             | K   | K   | K   | K   |
| T8  | a rule's own `GIVEN` restating a section input is an error                                          | probe `p3` (not in `doc/`: grep for the code and text) | C   | C   | C   | C   |
| T9  | covers every definition beneath, at any depth                                                       | `section-given.md:59-60`; tutorial `:187`              | K   | K   | K   | K   |
| T10 | a section runs to the next heading of the same or a higher level                                    | tutorial `:185`                                        | K   | K   | K   | K   |
| T11 | two headings, same name: two different facts                                                        | `section-given.md:61-66`; tutorial `:446`              | K   | C\* | C   | C   |
| T12 | a child redeclaring a name shadows it in its subtree                                                | `section-given.md:88-89`                               | K   | K   | K   | K   |
| T13 | visible upward and sideways when the only candidate                                                 | `section-given.md:90-92`; tutorial `:193`              | D   | D   | D   | D   |
| T14 | reaching two of one name: error; qualify, hoist, rename or bridge                                   | `section-given.md:93-103`; tutorial `:479-513`         | C   | C   | C   | C   |
| T15 | a qualified name starts at the outermost heading                                                    | `sections.md:246`                                      | S   | S   | S   | S   |
| T16 | two of one name at different kinds: file order may decide                                           | `sections.md` §6                                       | S   | S   | S   | S   |
| T17 | `WITH` reaches everything the callee relies on; `LET` does not                                      | `WITH.md:58-62`, `:88-91`                              | C   | C   | C†  | C†  |
| T18 | a call is all positional or all named                                                               | `WITH.md:27-28`; probe `p4`                            | K   | K   | K   | D   |
| T19 | naming a section input means naming every own input, except defaulted ones                          | `WITH.md:99-115`                                       | K   | K   | K   | D   |
| T20 | a `WITH` names only what it overrides; the rest keeps flowing                                       | `WITH.md:95-97`                                        | C   | C   | C   | C   |
| T21 | a `WITH` may name a section input only if the callee reads it                                       | `WITH.md:64-75`                                        | C   | C   | C   | C   |
| T22 | left of `IS` is the callee's input; the right is read at the call; checked against the `GIVEN` line | `section-given.md:263-302`                             | K   | K   | K   | K   |
| T23 | …except with two same-named headings, checked the older way                                         | `section-given.md:310-317`                             | D   | D   | D   | D   |
| T24 | a `WHERE` line hides a section input completely                                                     | `section-given.md:264-266`                             | K   | C   | C†  | C†  |
| T25 | one name, one value: supplying a rule that needs two of one name is an error                        | `section-given.md:142-189`; probe `p8`                 | D‡  | D‡  | D‡  | D‡  |
| T26 | an `@export` needing two of one name is refused                                                     | `section-given.md:196-200`; probe `p8b`                | D   | D   | D   | D   |
| T27 | a rule's own `GIVEN` never supplies a callee                                                        | R2; probe `p9`                                         | –   | K   | D   | D   |
| T28 | nothing supplied: "an assumed term" at `#EVAL`; the check passes                                    | `section-given.md:244-255`; tutorial `:305-315`        | C   | C   | C   | C   |
| T29 | a section input defaults at any call; a rule's own only at a named call (U1)                        | `TYPICALLY-ONE-BEHAVIOUR-SPEC.md:350`                  | K   | K   | K   | D   |
| T30 | at `#EVAL … WITH`, name every fact the question reaches                                             | tutorial `:346`                                        | C   | C   | C   | C   |
| T31 | a directive body does not open a section input's fields                                             | `field-opening.md:81-89`                               | K   | K   | K   | K   |
| T32 | an `@export` asks for exactly the facts reached                                                     | tutorial `:263`, `:301`, `:403`                        | S   | S   | S   | S   |
| T33 | `TYPICALLY` or `MAYBE`: optional on the form                                                        | `section-given.md:323-326`                             | K   | K   | K   | K   |
| T34 | `l4 batch`'s two limits                                                                             | `section-given.md:331-337`                             | D   | D   | D   | D   |
| T35 | Catala: every rule reading one must be exported, and every rule on the chain                        | `section-given.md:348-417`                             | D   | D   | D   | D   |
| T36 | "count the callers": suited to one file                                                             | `section-given.md:425-443`                             | D   | D   | D   | D   |
| T37 | a value does not cross `IMPORT`; `WITH` in the importer is refused                                  | `section-given.md:447-458`                             | D   | D   | D   | D   |
| T38 | an `@export` reaching an imported one is refused, even two `IMPORT`s away                           | `section-given.md:460-467`                             | D   | D   | D   | D   |
| T39 | a record-typed section input opens its fields                                                       | `field-opening.md:41-55`                               | K   | K   | K   | K   |
| T40 | every heading is one rung: two headings opening one field collide                                   | `field-opening.md:124-127`                             | S   | S   | S   | S   |
| T41 | an own input's field silently beats a section input's                                               | `field-opening.md:154-156`                             | S   | S   | S   | S   |
| T42 | nothing opens inside a regulative, `EVENT` or inert element                                         | `field-opening.md:77-80`                               | K   | K   | K   | K   |
| T43 | a computed field in a `DECLARE` sees no section input                                               | `field-opening.md:188-191`                             | K   | K   | K   | K   |

\* reading A; K under reading B.
† the change reverses the sentence on the page (a `WHERE`/`LET` local now supplies).
‡ deleted as a rule; its hazard returns silently (teach-1).

New rules each variant adds:

| #   | new rule                                                                                       | L1  | L2r | L2o | NO  |
| --- | ---------------------------------------------------------------------------------------------- | --- | --- | --- | --- |
| N1  | a heading's fact is never given by position                                                    | yes | yes | yes | –   |
| N2  | every call hands each heading fact on with `WITH`, or it takes its default (teach-2), or stops | yes | –   | –   | –   |
| N3  | a fill: what the call does not name is handed on from a matching name (which names: by F1)     | –   | yes | yes | yes |
| N4  | precedence: `WITH`, then a fill, then `TYPICALLY`, then an error (F7)                          | –   | yes | yes | yes |
| N5  | a heading's facts are not in scope in a directive under the heading                            | yes | yes | yes | yes |
| N6  | to use a rule from another heading, name its heading facts (or, reading A, match a name)       | yes | yes | yes | yes |
| N7  | a rule passed as a value has its heading facts filled where it is passed (F6)                  | –   | yes | yes | yes |
| N8  | renaming a local or an input can change what a rule you call receives                          | –   | –   | yes | yes |
| N9  | a `WHERE`/`LET` local, a binder and an opened field all fill                                   | –   | –   | yes | yes |
| N10 | every input is named; what a bare use of a rule is (F6)                                        | –   | –   | –   | yes |
| N11 | the positional exceptions: operators; open: mixfix, record construction, the prelude           | –   | –   | –   | yes |

### 3.2 Counts

Counted from the ledger above ("silent" in the third column means the proposal does not say; the last column lists the rules whose failure is a wrong answer with exit 0).

| variant | kept | changed | proposal silent | new | total | rules that fail silently                                                                        |
| ------- | ---- | ------- | --------------- | --- | ----- | ----------------------------------------------------------------------------------------------- |
| today   | –    | –       | –               | –   | 43    | 6: T3 (half), T12 (`sections.md:528-538`), T16, T23, T37 (an imported default), T41             |
| L1      | 19   | 7       | 7               | 4   | 37    | 5: T3, T12, T16, T41, N2 (teach-2)                                                              |
| L2r     | 18   | 9       | 7               | 6   | 40    | 5: T3, T12, T16, T41, T11 under reading A (teach-1); under reading B, N4's fall-through instead |
| L2o     | 17   | 9       | 7               | 8   | 41    | 9: T3, T12, T16, T41, T11, T17, T24, N8, N9 (teach-1, teach-3)                                  |
| NO      | 14   | 9       | 7               | 9   | 39    | 9: as L2o, on every input of every rule (teach-8)                                               |

The totals barely move, and counting is the wrong measure of what Meng called "hard to explain and teach".
What moves is the kind of rule.
The nine rules every variant deletes (T13, T23, T25, T26, T34–T38) are the ones that need a _why_ and bite late and far away: at publishing, at a backend, across an `IMPORT`, from a sibling heading.
The rules the proposal adds are local to the call and follow from one model (a heading's fact is an input of each rule under it); that is the gain, and it is layer 1's.
Layer 2 then adds two to four rules whose failures are silent, more of them under F1 reopened; the named-only variant deletes the positional rules (T18, T19, T29) but spreads the silent ones to every input.
The seven silent cells are the same in every column, so they are owed whichever variant is chosen.

### 3.3 The shortest honest explanation of each, for a lawyer

**(a) Layer 1 alone.**
A fact written under a heading, indented past the `§`, is an input of every rule under that heading and under every heading inside it.
It is never given by position, only by name: `WITH issuer IS …`.
When one rule under the heading uses another, it hands the fact on by name too, and a rule under another heading that uses one of these names the fact the same way.
A fact not handed on takes its usual value, if `TYPICALLY` gives one, or L4 stops and names it.
_Exceptions needed:_ "never by position" (a fact a rule lists for itself can be); and the last sentence is silent where the caller had the fact and forgot to hand it on (teach-2).

**(b) Layer 2, F1 as ruled.**
As (a), except that when one rule uses another, a heading fact the use does not name is handed on for you from a heading fact of the using rule with the same name and kind.
A fact a rule lists for itself is never handed on, even when name and kind match.
_Exceptions needed:_ the second sentence contradicts "as if each rule listed it"; and under reading A, two headings' same-named facts, which the tutorial calls two different facts, are joined whenever one heading's rule uses the other's.
Under reading B (only the same heading's fact) the explanation is shorter and exception-free: "inside a heading, the rules share its facts; to use a rule from another heading, say which of your facts is its fact."

**(c) Layer 2, F1 reopened.**
As (a), except that a fact the use does not name is handed on from whatever has the same name and kind where you use the rule: the rule's own inputs, its heading's facts, a `WHERE` or `LET` definition, the name an `EVERY` or a `GIVEN … YIELD` introduces, or a field of a record input; the nearest wins.
_No exception in the rule_, but three warnings a learner must carry because nothing will report them: renaming changes what is handed on; a `WHERE` line below a use changes the use above it; and `LET` and `WHERE` now change what a rule you call sees (the reverse of `WITH.md:89-91`).

**(d) Named-only.**
Every fact a rule takes has a name, and no fact is given by position.
When you use a rule you name the facts you want to set; every other one is handed on from whatever has the same name and kind where you use it, or takes its usual value, or L4 stops.
A fact under a heading is exactly the same as that fact listed on every rule beneath it.
_Exceptions needed:_ arithmetic and comparison keep position (§3.5); mixfix, record construction and the prelude are open; the warnings of (c) now apply to every input of every rule (teach-8).
It also removes what the tutorial calls "the one piece of L4 punctuation a reader of legal text will not expect", a rule's name followed by values (`what-a-section-needs-to-know.md:56`), which is a real point in its favour for this reader.

(a) and (b)-reading-B are the only explanations a lawyer can check against the printed page alone.

## 4. The legal-drafting analogy, tested

**Where it holds.**
"For the purposes of this Part" scoping is declaration factoring over a stretch of text, and layer 1 reproduces it when the definition sits on the Part's heading: Bribery Act 2010 s 7(5) opens "In this section—", and s 8(1) opens "For the purposes of section 7".
Statutory definitions fix the _kind_ of person a word means and leave _who_ to the case, which is exactly a typed input; the tutorial's Step 2 says so well (`:73-85`).
Two parties of the same kind are named by role in statutes ("C", "A", "P", "F" in Bribery Act ss 1, 6, 7) and contracts ("the Buyer", "the Seller"); matching by name handles that, where matching by type, as Scala 3's `using` and Kotlin's context parameters do (§5's table), could not tell two `Person`s apart.

**Where it does not.**

1. _Reach by words, not placement._
   BNA 1981 s 50(1), "In this Act, unless the context otherwise requires—", is a late section, not a heading over the Act; layer 1 makes the encoder move it (teach-4).
2. _"Unless the context otherwise requires"._
   Statutory definitions are defeasible by context (BNA s 50(1); Singapore's Interpretation Act 1965 s 2(2A): "If a written law provides for a definition to apply, the definition applies unless the context otherwise requires", read via lawplain, `IA1965` s 2, `https://sso.agc.gov.sg/Act/IA1965`); an L4 heading's fact is not.
   The proposal survives this: L4 makes the exception explicit (a child heading redeclaring the name, a `WHERE` line, a `WITH` at the call, a rename), and that should be taught as the L4 form of "unless the context otherwise requires".
3. _Meaning is not reference._
   The presumption of consistent expression is about meaning: as quoted in a search result, Scalia and Garner state it as "A word or phrase is presumed to bear the same meaning throughout a text; a material variation in terms suggests a variation in meaning" (_Reading Law_; I did not check a print copy).
   That licenses "same name, therefore same kind of thing", which is F3; it does not license "same name, therefore same value", which is what F1 fills on.
   The proposal's own §5 ("So in L4 a shared name is usually a shared referent") makes that step.
   The Bribery Act shows statutes reusing a letter for different referents (ss 1 and 6), sharing a referent across sections only by express words (s 8(1)), and mapping roles across sections explicitly (s 7(3)) (teach-1).
4. _Defined in one Part, used in another._
   Under layer 1 the other Part does not have the fact, which matches a definition confined to a Part; under reading A or F1 reopened, a call from the other Part joins the referents by spelling, which no drafting device does without words.

**Bennion s 21.3 and Courtauld v Legh: not verified.**
The proposal takes both second-hand from `PROPS-REDTEAM-2026-09-03.md:270`; two web searches on 2026-11-30 found neither the section number nor the case's text, so I make no claim about either.

## 5. Positionality: what the teaching would say

The proposal's line, "a section input is never given by position: name it with `WITH`, or let it be filled" (§3.1), answers "the end or the beginning?" with "neither", and it is the right answer for a learner who never un-hoists.
It needs two more sentences to be honest under positional calling: "if you move a heading's fact onto one rule by hand, it becomes an ordinary input with a position, and every call of that rule by position changes" (teach-5, loud); and, unless R1 is amended, "to name a heading's fact at a call, name every one of the rule's own facts too" (teach-7).
The elaborated position (trailing, R10) is never visible to a lawyer and should not be taught.
Named-only makes all of this disappear, which is its strongest teaching argument; its cost to this reader is the silent fills of teach-8, unless fills are restricted to a heading's own facts.

## 6. Forks

| fork | recommendation                                                                                               | the one reason that decides it                                                                                                                                                                                                                                                                                                       |
| ---- | ------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| F1   | Neither option as written: fill only from the same heading's declaration (reading B), with a near-miss error | It is the only option under which the printed page says where every implicit value comes from, and under which the tutorial's "two different P's" and the statute's practice of linking letters only by words (Bribery Act s 8(1), s 7(3)) both stay true. The raters' S10(a) reading is a same-heading case and is satisfied by it. |
| F2   | Section inputs only; no marker now                                                                           | A marker makes a second kind of rule `GIVEN` to teach, and its only teaching benefit (an exact textual expansion) needs F1 reopened as well (teach-5).                                                                                                                                                                               |
| F3   | Name, nearest binding, then type-check; error on mismatch                                                    | The fill must use the binding the reader's eye resolves (teach-10).                                                                                                                                                                                                                                                                  |
| F4   | Dropped: each rule takes the heading facts it uses, directly or through rules of the same heading            | It keeps the tutorial's "the boxes are the facts the question uses", and a form should not ask the public for facts the answer ignores (teach-6).                                                                                                                                                                                    |
| F5   | Error (R2's restatement half), while positional calling exists                                               | A restated input would be the only input in a `GIVEN` list whose calling convention is set by text outside the rule (teach-9). Under F8, "the same input" is harmless.                                                                                                                                                               |
| F6   | Yes for keyword-only inputs at the use; positional inputs stay a function                                    | It keeps "a bare name never silently becomes a call".                                                                                                                                                                                                                                                                                |
| F7   | Yes, scope before `TYPICALLY`, but a same-spelled near miss is an error, never a fall-through                | Falling through to the default when the reader can see a same-named fact in scope is the 991 shape (teach-1, teach-2).                                                                                                                                                                                                               |
| F8   | Favourable from this angle, only with F1 as recommended; measure the migration first                         | It deletes the positional rules and the least expected punctuation for a lawyer, but with scope fills it makes the prelude's `x`, `y`, `list`, `f` sinks (teach-8).                                                                                                                                                                  |

## 7. What I tried that the proposal survived

- **The interpretation-section analogy against layer 1.**
  For a definition placed on the heading it governs, layer 1 is exactly "In this Part, … means …", and it is _closer_ to statutes than today's sideways visibility (T13), which no statute has.
  It fails only for definitions placed elsewhere (teach-4).
- **"Unless the context otherwise requires".**
  L4 has explicit equivalents (child heading, `WHERE`, `WITH`, rename); the gap is a sentence of teaching, not a defect.
- **Two parties of the same kind.**
  Name matching with a type check handles role-named parties; the proposal is right to prefer it to type-directed filling.
- **`IMPORT`, publishing and backends.**
  Putting the input in the checked type deletes T34–T38, the material a learner today has to be told _why_ about ("count the callers", "every rung exported", "does not cross an `IMPORT`").
  That is the largest single teaching gain in the proposal, and it holds under every fork.
- **An unsupplied fact at `#EVAL`.**
  It becomes a check error at the use instead of "an assumed term" at run time (T28): loud earlier, and the tutorial's `#CHECK` advice (`:317-323`) survives unchanged.
- **Documents.**
  `l4 render` already states a heading's facts as "taken as given" at the section's opening (commit `296a3e2f1`), so layer 1 has a printed form a lawyer recognises; only fills lack one (teach-3).
- **A cross-heading call between same-named facts, under reading A.**
  `teach/p6-bridge.l4` answers 50 today and, on my reading, 50 under reading A: today's root supply already links same-spelled facts when a root reaches only one of them, and reading A gives the same answer by another route.
  Reading A fails only where a root reaches both (teach-1).
- **A `LET` written under another heading.**
  `teach/p13-let-outside.l4` silently ignores its `LET` today (50); F1 reopened would honour it (5), and F1 as ruled or reading B would refuse it; both repair a silent hazard of today.
- **The positionality question.**
  "Neither" is a correct and teachable answer for every learner who does not un-hoist by hand; the failures around it are loud (teach-5, teach-7).
