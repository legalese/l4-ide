# Section `GIVEN` as factoring, props as filling: a proposal

**Status:** proposed, not landed (2026-11-30), version 3, revised after its re-check.
Nothing here is built.
Version 1 (commit "specs: propose section GIVEN as factoring and props as filling, before the red team") was red-teamed the same day by six independent reviewers (§10).
Version 2 combined their repairs; tracing it by hand through their own probes showed that one of its rules, "no upward inference", lost behaviour that works today, and version 3 replaces it (§11, §12).
Version 3 was re-checked the same day by two of the six, `sem` and `dyn`, against their own witnesses: both answered SURVIVES on the recommended defaults (B1-a, B7-a), and under B1-c, the option Meng leans towards, `dyn`'s alpha-renaming finding (`dyn-2`) still stands; the gaps they found are folded into this text (§10, §11), and the other four reviewers have not seen version 3.
It would become true when the two layers of §3 are implemented in the type checker, `L4.Discharge` as a separate pass after checking and the evaluator's run-time workarounds of §4 are deleted (the pass's fixpoint moves inside the checker, §3.1), and the acceptance bar of §8, as Meng rules it, is met.
The decisions only Meng can make are the cards of §6; nothing marked "assumed" is ruled.

**Owning documents.** The rulings this proposal would amend live in `IMPLICIT-PROPS-DESIGN.md` §11 (R0–R14, R-X1–R-X4) and `TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2 (U1).
The design they rest on is `PROPS-REDTEAM-2026-09-03.md`.
This file proposes; a ruling taken on it is recorded in `IMPLICIT-PROPS-DESIGN.md` §11, which points here.
The red-team reports, the brief they worked from and their probes are in `section-given-redteam-2026-11-30/` beside this file.

---

## 1. Why this exists

On 2026-11-30 Meng said that section `GIVEN` was "grinding my gears" and asked whether to deprecate it and keep it off `main`.
His first choice, said the same day: "make the damn thing work, but if we can't, even if we re-envision it significantly, then we'll have to deprecate it."

What he said shapes this proposal:

- "I like the general idea that a section GIVEN is simply an algebraic factoring out of parameters that distribute to all functions in that section."
- On the React-props behaviour that ruling R2 refused (a caller's `GIVEN` supplying a callee's input of the same name), he is "leaning towards reopen", and asked "whether we can make the section syntax orthogonal from the props passing".
  The props passing "just has to survive the objection that every language that did this dynamic stuff thought it was a bad idea."
- "Maybe we should have designed the language to be named-parameters and not positional, from the beginning." §3.7 reports what the red team found.
- "If we need to revisit rulings as part of making this design work, I'm very open to that. We can treat all the work that has been done to date as basically an exploration — 'plan to throw one away'."
  So the rulings cited below are evidence, each with the measurement or witness that decided it, and **not constraints on this design**.
  Where this proposal departs from one, it says which and why; a departure is ruled only when Meng rules it.

**Acceptance bar, accepted by Meng 2026-11-30 (in conversation, option "That test, then decide").**
Put each rule's section inputs into its checked type, delete the evaluator's run-time guessing, and then all open section-`GIVEN` issues plus hand-threaded parity cases pass (the same program with the parameters written by hand gives the same answer).
If that cannot be met, section `GIVEN` is deprecated.
The red team found the bar cannot be met as worded and an amendment is proposed (§8, card B5); the bar as accepted stands until Meng rules on it.

**What the red team's evidence did to the design, in one paragraph.**
The mechanism changes less than version 1 said: today's read-set fixpoint survives, moved inside the checker and recorded beside each rule's type in the module interface (§3.1); what goes is the second arity, the evaluator's guessing at it, and the refusal at `IMPORT`, so the input crosses `IMPORT` with the rule.
The semantics, for the default options of §6, change much less than version 1 proposed: who must be given a heading input, and where its value comes from, end up close to what R2, R3 and R-X3 already ruled, now resolved by declaration identity and delivered across `IMPORT`.
The re-envisioning Meng leaned towards, filling a callee from a caller's ordinary inputs by spelling, is card B1, and the red team split on it: four reviewers against, the corpus measurement for.

---

## 2. What is wrong today, by cause

Measured 2026-11-30 against `origin/unstable` at `5854b575c`.

**Where it is.**
Section `GIVEN` is only on `unstable`: `origin/main` has no section field on `MkSection` and no `jl4-core/src/L4/Discharge.hs`.
Ruling R-X1 (2026-09-07, `IMPLICIT-PROPS-DESIGN.md` §11.20) holds the `unstable`→`main` wave until R-X2 and R-X3 are built; R-X2 is built, R-X3's end state is not.

**Who uses it.**
Counted as an indented `GIVEN` whose previous non-blank, non-comment line is a `§` heading, or a `GIVEN` on the heading line:
100 of 937 `.l4` files under `jl4/examples`, of which 77 are under `ok/` and `not-ok/` (tests of the feature itself) and 5 under `legal/`; none under the canon mirror; 22 of 123 under `doc/`; 1 of 10,884 in `legalese/commons` at `c70407275`; 0 of 468 in `legalese/solutions`.
So every corpus figure in §10 about what factoring would do is counterfactual: it asks what would happen if an encoding's repeated inputs were factored, not what happens to section `GIVEN`s that exist.

**How it works.**
The checker types each rule as written.
Afterwards `L4.Discharge` appends every section binder a rule reads, directly or through its callees, as trailing parameters (`Discharge.hs`, module header).
So the checked type and the run-time arity disagree: "discharge appends its trailing parameters afterwards, so the type never records them" (`IMPLICIT-PROPS-DESIGN.md` §11.19).
Discharge runs per module, so an importer sees the type without the extra parameters, and the evaluator guesses whether a closure "really" has hidden parameters (`dischargedImportClosure`, `matchGivens'`, `autoApplyDischargedImport`; `Machine.hs:6086-6150`, with further call sites at `:2970`, `:2978`, `:3331`, `:3334`, `:8439`, `:9741`).
The non-Haskell backends read the module from before discharge (`Discharge.hs` header; R10).

**The issues, sorted by cause.**
Fifteen issues on `smucclaw/l4-ide` match the search "section GIVEN" (7 closed, 8 open).

| cause                                                                                                          | issues               | state                                 |
| -------------------------------------------------------------------------------------------------------------- | -------------------- | ------------------------------------- |
| the input is not in the checked type, so an importer, a function-valued result or a printer sees another arity | #1115, #1118         | closed by widening the run-time guess |
|                                                                                                                | #1119, #1120, #1121  | open                                  |
| tools see different views of one rule (batch, service, backends)                                               | #1000, #958          | closed                                |
| a name is matched by spelling, not by the binder's identity                                                    | #956, #960           | closed                                |
|                                                                                                                | #982 (field opening) | open                                  |
| documentation stale                                                                                            | #990                 | open                                  |
| needs re-triage (below)                                                                                        | #951                 | open                                  |
| matched by the search, not attributed here                                                                     | #992, #1086, #1117   | #992 closed; #1086, #1117 open        |

**#951, re-run 2026-11-30 on the snapshot build.**
The issue's request row no longer matches the wizard's field names: `l4 batch jl4/examples/canon/us/regcf/regcf-wizard.l4 --fixed-now 2021-06-01T00:00:00Z` answers "Missing required fields 'plan.a bad actor disqualification', …", while `--validate-only` on the same row reports `"errors":[]`.
The input the issue names is an `ASSUME` again, restored on 2026-09-08 (`canon/us/regcf/regcf.l4:485-494`).
So the defect as filed is not reached, and the validate-versus-run disagreement it now shows is in the family of #1086; it is not counted against section `GIVEN` here.

**#992, #1086, #1117.** GM's helper counted #992 and #1117 as partly specific to section `GIVEN` (2026-11-30, unchecked); this proposal neither claims nor tests them.

The rule this proposal carries from the third row into every part of the design: **a heading input is resolved by the identity of its declaration, never by its spelling.**

---

## 3. The proposal

### 3.1 Layer 1 — a heading's `GIVEN` declares a fact once

A `GIVEN` under a section heading declares an input once for its heading, instead of repeating it in every rule's own `GIVEN`.

```l4
§ `1. Issuer eligibility`
    GIVEN issuer IS AN IssuerProfile

GIVETH A BOOLEAN
`is a reporting company` MEANS issuer's `files reports`

GIVETH A BOOLEAN
`is disqualified` MEANS issuer's `a disqualifying event`
```

**The algebra.**
Meng's factoring, `p·f + p·g = p·(f + g)`, holds with the zero terms dropped: the input distributes to every definition that needs it (§3.2), and a definition that needs nothing takes nothing.
Factoring every input onto every definition in reach, needed or not, would give 26% of canon rules that have inputs, and 30% of commons, an input they never read, including 13 canon and 87 commons `@export`s (red team `corpus-2`); no reviewer recommended demanding those (fork F4).

**The checker computes it, and the result is part of the rule's type.**
Which heading inputs a rule needs depends on which rule each name resolved to, and the checker infers bodies in declaration order, not dependency order (the comment at `TypeCheck.hs:6247-6253`; `stronglyConnComp` is used once, at `:7281`), so a rule's needs cannot be known before, or during, the check of a body that uses it.
The shape that works: check every body with needs ignored (a use has its result type whatever it needs, so needs do not take part in unification); solve the needs as a least fixpoint over the resolved module; rewrite every use with its fills; and record the needs in the module interface (re-check `sem v3-3`).
That is today's `readSets` and `rewriteExprs` (`Discharge.hs:139`, `:318`), run inside the checker instead of after it.
The needs sit on the rule's type scheme beside its type, not inside the function type `Fun`, or a 0-ary rule of type `NUMBER` with a need would stop unifying with `NUMBER`.
Hover, the export schema, the module interface an importer reads, the printers and every backend see one signature.
Nothing is appended after checking, so there is no second arity for anyone to guess at, and the input crosses `IMPORT` with the rule.
That removes the cause of #1115 and #1118; #1119 also needs §3.2's rule for a rule used as a value, and #1121 needs the `Filled` mark of §3.2 so that the printer shows the same text in one file and in an importer.

**Each copy of the input in a rule's signature is marked** with the declaration it came from (`FactoredFrom`, carrying the declaration's identity).
The fill rule needs it, and so do the document renderer, which today says "The following are taken as given" from the section's `GIVEN` (`Export/Document.hs:300`, `:942-947`; red team `tools-8`), and NLG.

**There is no plain-L4 spelling of the result.**
A rule's own `GIVEN` cannot today be marked keyword-only, and a hand-written twin's inputs are positional (`sem/p23.l4`: `f 2 4` binds an ordinary second input by position); so the core needs a place for keyword-only inputs before layer 1 can be built, and the re-check puts it on the type scheme, as above, rather than in `Fun` (red team `sem-5`, `teach-5`; re-check `sem v3-3`).

**Position: heading inputs are keyword-only, which is already ruled.**
R1 (2026-09-04, §11.2): "Implicits are keyword-only: at a positional site they flow or default."
U1 (2026-11-17, `TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2): "a section input flows, or takes its default, at either kind of call."
So a heading input is never written positionally; the teaching line is "a rule's own facts by position, a heading's facts by name".

**Reach: which rules may name it (card B2).**
Version 1 said the input reaches the section and its subsections.
That is `§`-subtree scoping, which `PROPS-REDTEAM-2026-09-03.md` §5 item 2 rejected because statutes put interpretation sections beside the provisions they govern, and its witness is in the tree: `legal/british-citizen-act.l4:3-8` declares inputs under `§§ Assumptions` that are read at `:117-121` under the sibling `§§ Expanded version`; `legal/promissory-note.l4:226` is read at `:300` under a sibling heading (red team `sem-2`, `teach-4`, `corpus-6`, `tools-7`).
Statutes say the reach in words: "In this Act", "For the purposes of section 7" (Bribery Act 2010 s 8(1), quoted by red team `teach`).
Reach only decides who may write the name in a body; who must be given the input is §3.2's question, and it does not depend on reach.
Three readings:

- **B2-a, the heading it is written under and its subsections.** An input that governs the whole Act is written on the Act's heading. Simplest to teach; the encoding stops mirroring where the statute put its interpretation section; the two `legal/` files move their `GIVEN`s up.
- **B2-b, a stated reach.** The `GIVEN` may name the headings it applies to, as a drafter does; without a clause it reaches its own subtree. Mirrors the statute; one more construct.
- **B2-c, the module**, nearest-ancestor first, as today.

**Directives are inside the reach (assumed, not ruled).**
Version 1 excluded `#EVAL` and `#ASSERT`, which left a heading input in an `#ASSERT` unbound and broke `l4 prove`: 16 of its 17 fixtures use a section `GIVEN`, and `doc/concepts/reviewing/proving-assertions.md:13` teaches the idiom (red team `tools-1`).
A directive is a root (§3.2): `l4 prove` reads an unsupplied heading input as "for every value", and `l4 run` gives today's answer, evaluating lazily and reporting an input it needed and was not given (red team `sem-8`; three `ok/` goldens pin that text).

**Computed fields (assumed, not ruled).**
A computed record field may read a heading input today (`sem/p4.l4`; `Discharge.hs:351-353`), so a projection `p's adult` is a use like any other and elaborates to an application, as today (red team `sem-9`).

**Restatement (card B3).**
A rule whose own `GIVEN` names an input already in reach: an error (R2; recommended by `sem`, `dyn`, `teach`), or the same input at the same type and an error at a different one (recommended by `tools`, because `l4 batch` re-prints and re-checks a module, `Batch.hs:357-361`, and by `corpus`, because adopting a section `GIVEN` over existing rules would otherwise force deleting the line from 819 canon rules for each file's most common input alone).

### 3.2 Layer 2 — needs pass up, values pass down, by declaration

**The rule (assumed as the default).**

1. **A rule needs a heading input if it reads it, or if it uses a rule that needs it and the use does not supply it.**
   The need is the declaration itself, carried by identity, not a name.
   The identity must be the same in every module that sees the declaration (its module and the declaration, not a per-check `Unique`), so that a library reached by two import paths gives one need and not two of one spelling (re-check `dyn v3-6`; what it is made of is open, §9).
   It is recorded beside the rule's type, in the module interface (§3.1), so it crosses `IMPORT`: an importer's rule that uses a library rule needing `the rate` needs `the rate` too.
2. **At every use, a need the use does not supply is filled from the caller's own need for the same declaration.**
   Inside a heading, and anywhere downstream, no call restates a heading input: the value passes down the same path the need passed up.
3. **At a root** (a directive, an `@export`, a request to the service), a need is supplied by `WITH`, or by the request; failing that, by the input's `TYPICALLY`, which is presumed and listed as today; failing that, it is not supplied, and evaluation reports it only if it is needed.

This is GHC's `ImplicitParams` propagation (a `?x` constraint rises to where `?x` is bound) and today's read-set `R(f)` (`Discharge.hs:113-117`), with two differences: the need is a declaration, not a spelling, and it is in the checked type.
So the read-set is not retired, as version 1 claimed; it becomes the rule's type.
A misspelt name is still an error at the definition and never a need: only declared heading inputs pass up (`PROPS-REDTEAM-2026-09-03.md` §5 item 6's witness is about resolving an unknown name, which this does not do).

**Locals carry no needs (assumed, not ruled; today's rule).**
A `WHERE` or `LET` local's reads are needs of the rule it belongs to, and a `WITH` on a local is refused: `` `via local` MEANS base WITH rate IS 5 WHERE base MEANS reader `` is `check/unread-implicit-supply` today (`dyn/v3a.l4`).
So `(mid WITH rate IS 5) PLUS base WHERE base MEANS reader` answers 6, the rule `mid` taking 5 and the local the root's default 1 (`dyn/v3c.l4`, today).
The other choice would let GHC's pitfall quoted in §5, a local binding's meaning changing with its signature, back in (re-check `dyn v3-5`).

**What it keeps from today**, re-run on the snapshot build:
`sem/p17.l4` `#EVAL usesK WITH limit IS 2` answers 4 (a rule in another section that only calls a reader acquires its need, and the root supplies it);
`sem/p1.l4` ``#EVAL `the mid reader` WITH dl IS 9`` answers 100;
`sem/p19.l4` (`§ A GIVEN x`, `§§ B GIVEN x`, `b MEANS x PLUS a`) answers 12, because `b` needs both declarations and each takes its own default.
Version 2's "no upward inference" lost the first two and, with its near-miss error, refused the third (§12).

**A rule used as a value** (passed to `EVERY`, returned, given as an argument) needs what it needs where it is used, and its own positional inputs remain a function, elaborated as a lambda over them (fork F6; red team `tools-3`, `sem-5`).
That is the shape of #1119's `` `adder` 5 ``, and trailing positional fills alone do not give it a core form: `adder` has no inputs of its own, so `adder` would be applied to 5 and to a trailing `rate`, which is today's one-file failure in #1119; an application's head is a name (`Syntax.hs:316`), and `(adder 3) 5` is a parse error (`sem/p26.l4`, today).
One of two rules is needed, a build choice: the evaluator applies a call's `Filled` arguments to the rule first and the rest to its result, a static rule keyed on the mark that replaces `matchGivens'`'s guess; or the elaborator binds the filled rule to a minted local and applies that (re-check `sem v3-4`).

**A `WITH` naming only needs leaves a rule a function (part of card B6).**
`addl WITH limit IS 5`, where `addl` has inputs of its own, is `addl` with `limit` fixed and its own inputs still to come; today it is `check/missing-named-arguments` (`sem/p24.l4`).
It is the written form of what §3.2 does unwritten, and the only place to supply a need that arises inside a directive's argument, as in `#EVAL apply addl` (re-check `sem v3-5`).
It is a call that names some inputs and leaves others, which is what R1 rules out, so it goes with card B6 and not with the assumed rules.

**Fills are positional arguments with a mark.**
After checking, a filled need is an ordinary positional argument, trailing the rule's own inputs (R10), carrying a `Filled` mark (by need, by pun, or by default).
Catala, OpenFisca, Docassemble and Blawx refuse named application and DMN reports blocking problems on it, and the WASM lowering treats every named application as a record (`jl4-mlir`, `Lower.hs:2097`, read, not run); positional fills fix Catala outright (red team `tools-3`).
The renderer, NLG and printer drop or show the mark as they already do W4's `DefaultFill` (`Nlg.hs:978-983`, `Print.hs:1048-1061`).

**Field opening resolves by identity (assumed, not ruled).**
A bare field name opened from a heading input (R5) is that input's field, by the input's declaration, so a `WHERE` local or a nearer definition spelled like the input cannot capture it; that is #982's repair, which spelling-based opening cannot give.
A rule's own input's opened field keeps today's rank over a same-spelled heading input (`sem/p14.l4` answers 50 today, and §12 holds it there; re-check `sem v3-6`).

### 3.3 A caller's own inputs, locals and binders: the pun, and card B1

Under §3.2, a caller's ordinary `GIVEN`, `WHERE`/`LET` local, quantifier or lambda binder never supplies a heading input, even when it shares the input's spelling (R2, as ruled).
To pass one, the call says so, in one word:

**The pun (assumed as the default; spelling open).**
`WITH issuer` means `WITH issuer IS issuer`: the heading input named `issuer` takes the `issuer` in scope at the call.
It is type-checked like any `WITH`; a mismatch is an error, not a reason to look further out (red team `dyn-5`, `sem-7`).
This is OCaml's `~issuer` (OCaml manual, as relayed in `dyn-primary-sources.md`); JavaScript's `{ issuer }`, Rust's field-init shorthand and Haskell's `NamedFieldPuns` are the same idea, cited from recollection and not from the relayed sources.
The name is written at the call, so the source of the value is on the printed page, in a diff and in `l4 render`, which an inlay hint is not (red team `teach-3`).
A pun that supplies a heading input with itself, which an incomplete rename leaves behind, does nothing, and is refused, as `unread-implicit-supply` refuses the other `WITH` that does nothing (assumed, not ruled): today ``all (GIVEN member YIELD `is of age` WITH applicant IS applicant) household`` answers `TRUE` where the same line with the binder still named `applicant` answers `FALSE` (`dyn/v3d.l4`; re-check `dyn v3-4`).

**Card B1: whether to go further.**

- **B1-a, the pun only.** Recommended by `sem`, `dyn`, `teach` and `tools`.
- **B1-b, a whole-call marker** that opts one call into filling every unsupplied heading input from same-spelled names in scope, as Haskell's `RecordWildCards` does with `{..}`. The call shows that it depends on names in scope, without listing them.
- **B1-c, unwritten fill by spelling** from the caller's own `GIVEN`s, locals and binders: R2 reopened, the React-props behaviour Meng leans towards. Recommended by `corpus`.

The evidence for B1-c is strong for programs as written: such a fill would pass the value the call passes today in 99.1% of canon slots and 97.3% of commons, 202 of 202 `WHERE`/`LET` locals with a readable type, and 153 of 154 binders (red team `corpus`).
The evidence against it is about programs under edit: alpha-renaming a lambda binder or a `WHERE` local changes the answer with exit 0, and no system in §5's table has that property (red team `dyn-2`, `teach-3`).
`dyn/p2b.l4` shows both sides at once: today `` `every member is of age` WITH household IS (LIST alice, bob), applicant IS alice `` answers `TRUE`, because the lambda's binder `applicant` does not reach `is of age` and the root's `alice` does; under B1-c the binder fills it, so the rule no longer needs `applicant`, and the directive as written is refused for supplying an input the rule does not read (`check/unread-implicit-supply`; `dyn/v3b.l4`, with the fill written by hand, is refused that way today).
With the root's `applicant` dropped it answers `FALSE`, which is what the rule's name says, and renaming the binder to `member` makes the original directive check again and answer `TRUE` (`dyn/v3d.l4`; re-check `dyn v3-2`, which corrects the red team's first report and version 3's first text).
So under B1-c a binder's name decides whether the rule has the input at all, and with it the rule's type and, for an `@export`, its request schema.

**Near miss (card B7).**
Under B1-a and B1-b, a caller may hold a name spelled like a need that is a different declaration: its own `GIVEN`, a local, a binder, or another heading's input (`dyn/p1a.l4`'s two `threshold`s; `teach/p11-where.l4`'s `WHERE` local `the fee`; `sem/p19.l4`'s nested `x`).
Under §3.2 nothing is lost there: the need passes up and today's answer stands (`FALSE`, 40 and 12 respectively, re-run on the snapshot build).
What is lost is the reader's expectation, so the choice is:

- **B7-a, a warning** naming both declarations and offering the pun. Recommended here, after the trace of §12, because under §3.2 nothing silent hides behind it; `dyn` now agrees, on two conditions: the warning appears in `l4 check` and `l4 run` output and in the goldens, and it can be answered, by a spelling that says "I mean two" or by firing only where the caller's same-spelled name is its own `GIVEN`, a local or a binder, because `dyn/p1a.l4` is the pattern R3 was ruled to allow, and a warning that cannot be answered gets switched off (re-check `dyn v3-6`).
- **B7-b, an error.** Recommended by `teach` and `dyn` for version 1, where the alternative was a silent fall-through to `TYPICALLY`; under §3.2 it would turn the three probes above, which answer today, into check errors.

**A `WITH` the value's type cannot place is refused (assumed, not ruled; today's rule).**
A `WITH`, or a pun, that names a spelling held by two needs of the same type is refused, at a root and at any call: `teach/p8d-with.l4` and `sem/v1.l4` are `check/ambiguous-root-binders` today, and inside a rule `AmbiguousImplicitSupply` refuses the same (`TypeCheck.hs:340`).
There is no qualified spelling to tell them apart (``#EVAL b WITH `A`.x IS 5`` is `check/not-a-function` today, `sem/v1q.l4`).
Two needs of one spelling and different types are told apart by the value, as today: under one heading with `foo IS A NUMBER` and `foo IS A BOOLEAN`, `both WITH foo IS TRUE, foo IS 4` answers 5 and `bar WITH foo IS 1` answers 3 (`sem/v4.l4`, the shape of `ok/section-given-tdnr.l4`); version 3's first text, which refused any spelling held by two needs, would have refused both (re-check `sem v3-2`).
An `@export` whose needs hold two declarations under one spelling is refused at the export, whatever their types, because a request row has one key for both: `l4 batch` refuses `sem/v2.l4` (two `NUMBER`s) today, and refuses an export over `sem/v4.l4`'s `NUMBER` and `BOOLEAN` `foo` too (`parent/v4export.l4`, 2026-11-30); the bridge is a `WITH` or a pun at the inner use (re-check `sem v3-1`).

**The left side of a `WITH` names one of the callee's needs** and is looked up there, not in the caller's scope, so a caller outside a heading's reach can supply a need it could not name in a body (`sem/p17.l4`).
Because the callee's needs are known only after the fixpoint (§3.1), checking a `WITH` that names a need moves into that pass, and the fixpoint's "the use does not supply it" depends on that check; the two are solved together, which no reviewer has examined (§7).
Today's check that a `WITH` names a section input matches its spelling against the module's own section binders (`isSectionBinderSupply`, `TypeCheck.hs:6193-6196`), which the `sem` reviewer reads as the reason #1120 fails (re-check `sem v3-6`).

### 3.4 Calls: own inputs by position, heading inputs by name (card B6)

R1 (2026-09-04) ruled every call "entirely positional or entirely named", in Meng's words: "i'm minded to allow all positional or all by-name but not allow an admixture of styles".
Under this proposal every override of a heading input on a rule with its own inputs would then rewrite the whole call by name; today ``#EVAL bump 3 WITH `the rate` IS 5`` is `parse/unexpected-WITH` (red team `teach-7`, `teach/p4-mixed.l4`).
The card: allow a call to give its own inputs by position and heading inputs by name, `bump 3 WITH the rate IS 5`, or `bump 3 WITH the rate` with the pun, as Python, OCaml and Swift allow; or keep R1.
`PROPS-REDTEAM-2026-09-03.md` §5 item 7 rejected the mixed grammar because it was "never parsed, never live"; under this proposal it is the shape every override takes.

### 3.5 The `IMPORT` and `@export` boundaries

**R-X3's end state is delivered by §3.2.**
R-X3 (2026-09-07, accepted): "make the import transparent — the caller's value reaches the binder".
Because a need is in the type and passes up across `IMPORT`, an importer's `@export` that uses a library rule needing `the rate` lists `the rate` in its schema, and a request's value reaches the library's input.
Version 2's "no upward inference" did not deliver it: with it, `export-refused.l4` and `chain-refused.l4`, which refuse loudly today, would have taken the library's `TYPICALLY` silently, and a hand-written twin answered 5 for a row that supplied 0.5 (red team `tools-2`, `tools-5`).
Under §3.2 a default is taken only at a root, where it is presumed and listed and the hard-presumption switch withdraws it as today (T4b, `EvaluateLazy.hs:127-137`), so T4b needs no re-ruling.

**What propagation across `IMPORT` does to schemas.**
A library that adds one read of a heading input changes the type and the export schema of every rule above it, in every importer, with no edit downstream.
That is the design; it is visible only where an importer's `schema.golden` is under a goldened glob (`CLAUDE.md` §3.1) (re-check `sem v3-3`, `dyn v3-3`).
If the importer's export already needs a same-spelled, same-typed input from another declaration, the upgrade makes the export refused, loudly, and the importer's way out is a bridge at the inner use or a rename.
Whether an importer may name a library's heading input by bare name in a body at all belongs to card B2; today the name leaks in, and `sem/v5.l4`, which imports a library heading `rate` and declares its own, is `check/ambiguous-identifier` between the two (re-check `sem v3-1`).

**At the request boundary a need is still a spelling, and today's rule already guards a rename.**
A library's heading-input names become request keys of every export downstream of it, in modules whose source never mentions them, and a request names a need by its spelling.
So renaming a heading input that has a `TYPICALLY` would silently default every client still sending the old key, were the stale key ignored (re-check `dyn v3-1`).
It is not: since W3, a key that matches nothing is refused in any request object where a default was filled, naming the nearest declared name, and is ignored elsewhere, by design (`TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.1, review M1, decided by Claude on 2026-10-02 and pending Meng's review; tested at `jl4/tests-cli/Main.hs:4983`).
On the snapshot build, an export over a heading input renamed to `the levy rate` with `TYPICALLY 3`, sent `{"amount":2,"the rate":5}`, answers `"status":"error"` with "Unknown field 'the rate' (did you mean 'the levy rate'?)" (`parent/renamed-lib.l4`, 2026-11-30).
What version 3 has to keep is that a default taken by a need that crossed `IMPORT` counts as filled for that rule (§8, item 5).
The case it does not cover, by the spec's wording and not probed: a renamed `MAYBE` input with no `TYPICALLY`, whose stale key is ignored and which then takes `NOTHING`, because D7.3's `NOTHING` does not count as a filled default.
Version 3's first text called the ignoring of a key with no default filled (`{"amount":3,"amuont":5}` answering with success) a defect of the current tree; it is the designed half of the same rule, and that claim is withdrawn (§11).

### 3.6 Prop drilling, before and after

Today, without section `GIVEN`, a value used three calls down is a parameter of every rule in between and an argument at every call.
Under this proposal, rules under a heading with `GIVEN issuer IS AN IssuerProfile` need `issuer` where they read it, every rule that uses them needs it too, wherever it sits and across `IMPORT`, and no call restates it; whoever finally asks the question supplies it.
A call that means a particular issuer says so: `` `is disqualified` WITH issuer IS `the intermediary's affiliate` ``, or `WITH issuer` to pass the caller's own.

The teaching line this aims at: **a heading's `GIVEN` names a fact once; a rule needs the fact if it reads it or uses a rule that needs it; whoever finally asks the question supplies it, with `WITH`, or the form asks for it.**

### 3.7 Named-only calling: not pursued here

Meng asked whether L4 should have been named-only from the start.
The red team's answer, which this version adopts as a finding, not a ruling:

- **Positional application cannot be withdrawn**, because function types carry no input names: the parser always records none (`Parser.hs:2133-2138`), `FUNCTION FROM x IS A NUMBER …` is a parse error, and every prelude combinator calls its function input by position (`prelude.l4:45`, `:103`, `:115`, `:250`). Named-only could only cover calling a rule by its own name, which is where Swift ended up (SE-0111) (red team `named-1`).
- **Named-only filling would make two loud errors silent**: a rule passed as a value takes whatever its input's name finds in scope (an asymmetric relation flipped in `named/pA-asym.l4`; a real site of that shape is `british-citizen-act.l4:152`), and a recursive call that omits an argument passes the current value (0 instead of 600 in `named/pB-recursion.l4`; the tree has 203 self-calls, 71 mixing a changed and an unchanged argument) (red team `named-2`, `named-3`, `dyn-4`).
- **Mixfix calls are positional**, not a form of named application; version 1 had this backwards (red team `named-6`).
- **The corpus calls rules positionally**: about 99% of rule calls; 137 named rule calls in the four groups measured and none in canon; 8,766 positional rule calls in canon alone. The "thousand `WITH` sites" R1 cites are nearly all record constructions. Canon's working named style is a rule taking one record built by name (red team `named-7`, `corpus-4`).

None of the cited systems keeps argument names through a function value and also accepts a function whose names differ (red team `named`, §3a).
Named-only calling, if wanted, is a separate proposal that starts by giving function types named inputs, and filling must not follow from it (card B4).

---

## 4. What it deletes, and what it keeps

If built as proposed, these go:

- `jl4-core/src/L4/Discharge.hs` as a separate pass after checking; its fixpoint moves inside the checker (§3.1), and its result is recorded beside each rule's type in the module interface.
- `dischargedImportClosure`, the under-applied fallback in `matchGivens'`, and `autoApplyDischargedImport`, at every call site listed in §2.
- `CheckEnv.importedImplicitReaders`, `CheckResult.implicitReaders` and the `ImplicitCrossesImport` refusal (`IMPLICIT-PROPS-DESIGN.md` §11.19), which §3.5 makes unnecessary.
- The split in which the non-Haskell backends see an undischarged module (R10).
- The 0-ary `ASSUME` placeholder that `desugarSectionGivens` prepends (`Desugar.hs:958`); a root's unsupplied need replaces it (§3.2).

These stay, moved or re-stated:

- The read-set, as the rule's type (§3.2).
- The five post-check errors the pass computes today (`UnreadImplicitSupply`, `AmbiguousImplicitSupply`, `MisdeliveredImplicitSupply`, `AmbiguousRootBinders`, the export refusal; `TypeCheck.hs:331-369`) are each re-derived in checking or retired with a reason; `unread-implicit-supply` in particular must survive, or a `WITH` that does nothing becomes silent (red team `sem-10`).
- `Batch.hs:99` and `jl4-service/src/Backend/Jl4.hs:48` import `readSets` and `sectionBinders` today; both read the type instead.
- The presumption switch (`Discharge.hs:246-252`) becomes a switch over root defaults, which is all it governs today.

Size, by the `tools` reviewer's estimate for version 1 and as an order of magnitude only: 3,000 to 5,000 lines over about 30 files.

---

## 5. The objection: every language that had dynamic scoping gave it up

The objection is the right one to press.
Quotations in this section are as fetched by the red team's research helper and relayed (`section-given-redteam-2026-11-30/dyn-primary-sources.md`); the parent session did not re-fetch them.

**What was given up is dynamic binding of free variables at run time.**
LISP 1.5 and early Emacs Lisp looked up a free variable in a function body in whatever binding was most recent on the call stack; the costs were a function whose meaning depended on its caller (Moses, "The function of FUNCTION in LISP", MIT AIM-199, 1970), capture of a callee's private names, nothing checkable before running, and breakage under closures and laziness.
Common Lisp kept it for variables declared `special`, by convention spelled with earmuffs so that "you'll never accidentally use a dynamic binding where you intend to establish a lexical binding" (Seibel, _Practical Common Lisp_, ch. 6).
Emacs Lisp files still default to dynamic binding unless they declare `lexical-binding`, and Emacs 30's compiler warns when they do not ("Lexical binding avoids some name conflicts and allows the compiler to detect more mistakes", `etc/NEWS.30`).
Perl: "In general, you should be using my instead of local, because it's faster and safer" (`perlsub`).
`PROPS-REDTEAM-2026-09-03.md` §5 item 1 records the L4-specific version: dynamic binding "does not survive call-by-need".

**What languages keep adopting is static argument inference, and every successful form of it is marked.**

| system                                                       | what it fills                       | from what                            | how it is marked                                         |
| ------------------------------------------------------------ | ----------------------------------- | ------------------------------------ | -------------------------------------------------------- |
| Haskell type classes                                         | a dictionary                        | instances                            | by type; the constraint is in the signature              |
| GHC `ImplicitParams`                                         | `?x`                                | the caller's `?x`, or `let ?x`       | a sigil at both ends; the need is in the type            |
| Scala 3 `using` / `given`                                    | parameters marked `using`           | `given`s in scope                    | `using` at the declaration, `given` at the source        |
| Kotlin context parameters                                    | a `context(...)` clause             | the caller's context                 | by type; the clause at the declaration                   |
| Coq `Section`/`Variable`, Lean `variable`                    | section variables                   | (abstracted into each definition)    | declaration factoring; layer 1's model                   |
| OCaml labelled arguments, Haskell `NamedFieldPuns`, JS `{x}` | a labelled argument or field        | the variable of that name at the use | the name written at the use: the pun of §3.3             |
| Haskell `RecordWildCards`                                    | all fields of a record              | variables of those names in scope    | `{..}` at the use: B1-b                                  |
| Nix `callPackage`                                            | a function's named formal arguments | a package set                        | by name, from one designated set; a missing name is loud |

Of the puns row, only OCaml's labelled arguments are in the relayed sources; `NamedFieldPuns`, JavaScript's shorthand and `RecordWildCards` are from recollection (re-check `dyn`, §5).

And the cautionary rows, each a by-name or ambient fill that was walked back:

- **AngularJS** injected services into a function by its argument names; "this method will not work with JavaScript minifiers/obfuscators because of how they rename parameters", and its strict mode "throws an error whenever a service tries to use implicit annotations" (AngularJS 1.8 developer guide, dependency injection).
  That is the rename hazard of unwritten fill by spelling, in production.
- **Kotlin** replaced context receivers with context parameters; KEEP-0367: "One of the main objections to the previous design was the potential scope pollution … It becomes much harder to establish where a certain member is coming from."
- **Scala 3** redesigned Scala 2's implicits because they were "easily over-used and mis-used" and "failed implicit searches often give very unspecific error messages".
- **GHC `ImplicitParams`**: "Adding a type signature dramatically changes the result! This is a rather counter-intuitive phenomenon" (GHC User's Guide).

**Where this version stands against the objection.**
Layer 1 is Coq's and Lean's section variables, a static factoring of declarations.
§3.2 is `ImplicitParams` propagation with the sigil replaced by declaration identity: the need is in the type, it rises to a root, and the value comes back down the same path, so a callee means the same thing wherever it is called, and an edit elsewhere cannot redirect a fill except by a `WITH` written on the path, which is the intended way to redirect one (`dyn/v3c.l4`: `` `sum` MEANS (reader WITH rate IS 5) PLUS reader `` answers 6, and 105 with the root supplying 100, today; re-check `dyn`, §5).
The `dyn` reviewer's re-check found that propagation by identity brings back none of the failure modes of its first report, except that a request names a need by spelling (§3.5).
The pun is the marked, by-name fill that OCaml keeps, and, from recollection, Haskell, JavaScript and Rust too.
B1-c, unwritten fill by spelling from ordinary inputs, locals and binders, has no precedent in the table, and it is the one form the red team showed changing answers under alpha-renaming; it is what would have to survive the objection, and the evidence for it is that the corpus as written would mostly fill correctly.

**The L4-specific argument for names** stands in part.
Statutes are drafted under a presumption of consistent expression (Bennion, s 21.3 as cited in `PROPS-REDTEAM-2026-09-03.md` §2.3; the red team could not verify the section number, and nor has this session), and for inputs of declared types a by-name fill would be wrong in 0.1% of canon slots and 0.4% of commons (red team `corpus`).
It fails where names are short and types primitive: in commons, 51 of the 152 slots with a one- or two-letter input of primitive type would misfill (34%), against at most 1% otherwise (red team `corpus-3`), and statutes themselves link a reused letter across sections only in words (Bribery Act 2010 s 7(3), s 8(1); red team `teach-1`).

---

## 6. Decisions

**For Meng, on the bench "Section GIVEN Rulings"** (built 2026-11-30, <https://claude.ai/artifact/4YcKxTpDo9HqpErqrKeqaB>, store `l4-sectiongiven-1130`).
This table is the draft that went to the bench's advocates and skeptics; its recommendation column is superseded by the bench's, which the skeptics revised.
The bench added three options: B1-d (a caller's own `GIVEN` only), B4-c (a keyword-only marker on a rule's own `GIVEN`) and B7-c (split by what the caller's name is).
Rulings are recorded here as they are made.

| card | question                                                                                                                                                                                                                                                        | recommendation                                                                                                                                                 |
| ---- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| B1   | A caller's own inputs, locals and binders: the pun only (B1-a), a whole-call marker (B1-b), or unwritten fill by spelling (B1-c, R2 reopened)                                                                                                                   | B1-a (`sem`, `dyn`, `teach`, `tools`); B1-c (`corpus`); Meng leans toward a caller's own `GIVEN` supplying, which is B1-d (B1-c also takes locals and binders) |
| B2   | Reach of a heading `GIVEN` for naming it in a body: its subtree (B2-a), a stated reach (B2-b), or the module (B2-c); and whether an importer may name a library's heading input by bare name                                                                    | split; the witness is two `legal/` files and how statutes place interpretation sections                                                                        |
| B3   | A rule's own `GIVEN` restating an input in reach: error, or the same input                                                                                                                                                                                      | split: error (`sem`, `dyn`, `teach`); same input (`tools`, `corpus`)                                                                                           |
| B4   | Named-only calling: drop from this proposal, or pursue separately starting from named function types                                                                                                                                                            | drop from this proposal (`named`, `corpus`, `dyn`)                                                                                                             |
| B5   | The acceptance bar of §8: amend as proposed, or keep as accepted. The amendment reads "in its checked type" as recorded beside the type in the module interface, and "delete" as the separate pass deleted with its fixpoint moved into the checker (§8 item 1) | amend                                                                                                                                                          |
| B6   | Calls: allow own inputs by position with heading inputs by name in one call, and a `WITH` naming only needs on a rule with inputs of its own (§3.2), amending R1                                                                                                | allow (`teach-7`, `sem v3-5`); R1 is Meng's own ruling                                                                                                         |
| B7   | Near miss under B1-a/B1-b: warning or error                                                                                                                                                                                                                     | warning, answerable (§3.3), from the trace of §12; `dyn` now agrees; `teach` recommended error against version 1                                               |

**Assumed, not ruled** (each to be recorded with a reason when built, revertible alone): needs pass up by identity and are filled from the caller's own need (§3.2); unread inputs are not demanded (F4); directives are roots; computed fields may read heading inputs; field opening resolves by identity, keeping today's rank; a pun's type mismatch is an error (F3); a rule used as a value keeps its positional inputs as a function (F6); fills elaborate positionally with a mark; locals carry no needs; a self-supplying pun is refused; a `WITH`, pun or `@export` that the value's type cannot place between two needs is refused; the left side of a `WITH` is looked up among the callee's needs.
§3.2 is listed as assumed and not as a card because it is what R2, R3 and R-X3 already rule, resolved by identity; if Meng reads it as a departure, it becomes a card.

---

## 7. Interactions the build must answer

Each of these is a question, not a finding: checking a `WITH` against needs inside the same fixpoint that computes them (§3.3), which neither re-check examined; `TYPICALLY` (R8, U1–U4) and the presumption switch; deontic contracts, `WITHIN` deadlines and `HENCE` continuations reading a heading input (#1117, #1121); quantifiers and lambdas (`EVERY … WHOSE` reuses field opening, and the red team's probe of it did not parse, so it is untested); recursion and mutual recursion (needs are a least fixpoint, as discharge's are today, and the `sem` re-check found that `even`/`odd` and `fact` in `sem/p13.l4` hold under it; a fill on a self-recursive call that loops is stopped by the evaluator's step limit, red team `corpus-5`); an untyped heading `GIVEN` (`sem/p6.l4`), whose type is solved by whichever body uses it and must be solved before the interface is written, now that the 0-ary placeholder is gone (re-check `sem v3-6`); mixfix definitions; `l4 batch`, `jl4-service` and the export schema; `l4 prove`; the norm log; the non-Haskell backends; `prettyLayout` and the round-trip property; NLG and the document renderer; the LSP (hover showing a rule's needs, and inlay hints, are new work, red team `tools-12`); Scalpel's carve of `unstable` onto `main` (positions 53–56 and 54.5 in carve data dated October and 1 November, red team `tools`, unchecked here).

---

## 8. Acceptance bar

**As accepted by Meng on 2026-11-30** (§1): each rule's section inputs in its checked type; the evaluator's run-time guessing deleted; all open section-`GIVEN` issues plus hand-threaded parity cases pass.

**Why it cannot be met as worded** (red team):

- A hand-threaded twin does not always mean the same program: field opening ranks a rule's own input differently from a heading's, so one twin answers 3 where today answers 50, and the twin of `ok/section-given-tdnr.l4` is a `duplicate-name` error (`sem-3`).
- Two of the five `legal/` files read heading inputs from a sibling heading and have no twin until B2 is ruled (`corpus-6`, `tools-7`).
- Parity of `Result:` blocks cannot see the export schema, `l4 batch` under soft and hard presumption, the service, or the backends, which is where most of the change is (`tools-4`).
- #951's defect is not reached by its own repro on this tree (§2), and #1120 becomes moot rather than fixed.

**Proposed amendment (card B5):**

1. `L4.Discharge` as a separate pass after checking, and the evaluator workarounds of §4, are deleted, not bypassed; the same fixpoint over needs, run inside the checker and recorded in the module interface (§3.1), is what replaces the pass, and is not a bypass of it (re-check `sem v3-3`).
2. Each open issue of §2 attributed to section `GIVEN` (#982, #1119 by one of §3.2's two rules for `adder 5`, #1121) has a fixture under the right glob giving the answer its issue says it should; #1120 is closed as moot, with a fixture in which its repro (``#EVAL `the window` WITH rate IS 4`` across an `IMPORT`) answers 40; #951 is re-triaged before it is counted either way; the closed ones (#956, #960, #1000, #1115, #1118) keep theirs.
3. **Parity**, for each section-`GIVEN` fixture under `ok/` and each `legal/` file after B2's migration: a hand-threaded twin gives the same `Result:` blocks under the snapshot discipline of `CLAUDE.md` §3.2.1, and every fixture where a twin cannot mean the same is listed with the reason.
4. **Today's answers**: every probe of §12 answers as §12's "version 3" column says.
5. **Boundary parity**, for every `@export` in those files: the export schema, and `l4 batch` under soft and hard presumption on rows that supply each input and that omit each input, agree with the twin; and W3's refusal of a key that matches nothing, where a default was filled, holds when the default is taken by a need that crossed `IMPORT` (§3.5).
6. **Backends**: every backend that accepts a fixture today accepts it after, and the DMN, Catala and WASM outputs of the fixtures are compared.
7. `etc/verify-branch.sh` green.

If 1–6 cannot all hold, the proposal fails and section `GIVEN` is deprecated, which reopens R0's term half (`ASSUME` has no other replacement for its term role).

---

## 9. Not decided

The cards of §6; the spelling of the pun, of B1-b's marker if taken, of B2-b's stated reach if taken, and of the answer to a B7 warning; what a declaration's identity is made of across modules, and whether renaming a heading changes it (§3.2); which of §3.2's two rules gives `adder 5` its core form; whether layer 1 lands before layer 2 (red team `teach-2`: they should land together, or layer 1 should land with every fill written as an explicit `WITH`); migration of the 100 + 22 + 1 files of §2, most of them tests of the current mechanism; and the owners of the work in flight that a rewrite of discharge would touch (GM's list, unchecked: L4-Core #881, the TYPICALLY wave, Scalpel's carve, `l4 prove`).

---

## 10. Red team, 2026-11-30

Six reviewers worked independently from one brief (`section-given-redteam-2026-11-30/BRIEF.md`) on version 1, read-only, probing current behaviour with a snapshot of `unstable` (no core change since its build on 2026-11-27) and stating every "under the proposal" answer as their reading of a quoted rule.
Every verdict was **WEAKENS**; none was KILLS.

| reviewer | model     | angle                                     | verdict | the finding that decided it                                                                                                                             |
| -------- | --------- | ----------------------------------------- | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `sem`    | Fable 5.2 | semantics and the type checker            | WEAKENS | fill by spelling merges two headings' inputs (12 today, 22 under v1); factoring is subtree scoping; twins do not mean the same                          |
| `dyn`    | Fable 5.2 | prosecuting the dynamic-scoping objection | WEAKENS | spelling is still a binding: two sections' `threshold`s merge (`FALSE`→`TRUE`); alpha-renaming a binder changes the answer; fall-through to `TYPICALLY` |
| `named`  | Opus 5.5  | the named-only variant                    | WEAKENS | positional cannot be withdrawn; named-only filling makes a rule-as-value and a recursive call silently wrong; mixfix is positional                      |
| `corpus` | Opus 5.5  | measurement                               | WEAKENS | factoring creates fill sources the program never had (3–12% of calls pass something else); F4 has no cheap answer; short primitive inputs misfill       |
| `tools`  | Opus 5.5  | consumers and boundaries                  | WEAKENS | `l4 prove` loses its vehicle; R-X3 not delivered at an export; named fills break four backends                                                          |
| `teach`  | Opus 5.5  | the reader and the legal analogy          | WEAKENS | layer 1 is "a real teaching gain"; fill by spelling breaks the tutorial's two-`p` lesson and is invisible in print                                      |

What survived, by the reviewers' own account: the input in the checked type is implementable and removes the first cause of §2 (`sem`); static check-time filling removes run-time lookup and capture of a callee's private names (`dyn`); the base proposal with only heading inputs as sinks is untouched by the named-only angle (`named`); for programs as written, a same-named source holds the same value in 97–99% of slots (`corpus`, `dyn`); and layer 1 replaces two mental models with one and deletes the `IMPORT`, Catala, batch and sideways-visibility rules from the teaching (`teach`, whose count of rules a learner must hold moves from 43 today to 37–41, a change in kind more than in number).

Where they converged, versions 2 and 3 adopted it: resolve by declaration identity, never by spelling (`sem`, `dyn`, `teach`, `tools`); the pun for a caller's own values (`dyn`, `teach`); unread inputs not demanded and the read-set kept (`corpus`, `tools`, `teach` to drop them, `sem` to make them optional); directives inside the reach (`tools`, `sem`); positional fills with a mark (`tools`); named-only not pursued here (`named`, `corpus`, `dyn`).
Where they split, the question is a card in §6.

The reports are in `section-given-redteam-2026-11-30/` (`sem.md`, `dyn.md`, `named.md`, `corpus.md`, `tools.md`, `teach.md`), with the probes under `probes/`; the corpus reviewer's 61 MB of extracted data were not kept, and its scripts are.
The reports and the brief cite the reviewers' scratch folder as `redteam/`: `redteam/<id>/` is `probes/<id>/` here, except that the corpus reviewer's scripts and its two probes are at the top of `probes/`; `redteam/l4-snapshot` was a copy of `l4` built from `unstable` and is not committed; and any other file a report names there (probe outputs, `counts.json`, `exports.jsonl`, `corpus/`) was not kept.

**Re-check of version 3, 2026-11-30.**
The `sem` and `dyn` reviewers, with their first context intact, were asked one narrow question: do their own witnesses still break version 3, and does needs passing up open a new hole.

| reviewer | verdict  | what it found                                                                                                                                                                                                                                                                                                                                                      |
| -------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `sem`    | SURVIVES | no witness still gives a silent wrong answer, and no new silent one from propagation (mutual recursion, a rule as a value and laziness tried; diamond imports argued, not probed); on B1-a and B7-a; four gaps, each loud or build-time: `@export` with two same-spelled needs, the root refusal ignoring type, "before type checking", no core form for `adder 5` |
| `dyn`    | SURVIVES | under B1-a fill by identity removes `dyn-1`, `dyn-2`, `dyn-5` and `dyn-6`, and propagation brings back none of its failure modes; one silent gap, a need is still a spelling at the request boundary; the `p2b` account under B1-c was wrong; B7-a accepted                                                                                                        |

Their reports are `sem-v3.md` and `dyn-v3.md` beside the first ones, with the new probes (`sem/v1`–`v5`, `dyn/v3a`–`v3d`); every "today" answer this file cites from them was re-run by the parent session on the snapshot build.
Neither re-check covered `named`, `corpus`, `tools` or `teach`'s angles.

---

## 11. What review changed

So that a later editor does not silently undo a repair.

**Version 1 to version 2, from the red team:**

- §3.1 "That is the whole meaning", and its plain-L4 expansion, were removed: there is no such spelling (`teach-5`, `sem-5`).
- Reach became card B2, because subtree reach meets `PROPS-REDTEAM` §5 item 2's live witness (`sem-2`, `teach-4`).
- "Retires the read-set `R(f)`" was false and was withdrawn (`corpus-2`, `tools-6`, `sem-4`).
- Directives and computed fields came inside the reach (`tools-1`, `sem-8`, `sem-9`).
- Fill by spelling became fill by declaration identity, with the pun; unwritten fill by spelling became card B1 (`sem-1`, `dyn-1`, `dyn-2`, `teach-1`, `teach-3`).
- "An ordinary named call" became a positional argument with a `Filled` mark (`tools-3`).
- The `IMPORT` and export boundary got its own section (`tools-2`, `tools-5`).
- The named-only variant became a finding against pursuing it here, and its mixfix sentence was reversed (`named-1` to `named-7`, `corpus-4`, `dyn-4`).
- §4 listed what stays as well as what goes (`sem-10`); §5 said which successful systems are marked and which by-name fills were walked back.

**Version 2 to version 3, from tracing version 2 through the reviewers' probes (§12):**

- Version 2's "no upward inference" was replaced by §3.2's needs passing up by identity. Under version 2, a rule in another section that only calls a reader could not be supplied from the root (`sem/p17.l4`, 4 today), a root could not override a default two calls down (`sem/p1.l4`, 100 today), and an importer's `@export` silently took the library's default; §3.2 keeps all three.
- With that, R-X3 is delivered rather than needing re-ruling, and T4b is untouched (§3.5); version 2's boundary repair 1 was withdrawn.
- Version 2's near-miss error became card B7, recommended as a warning, because under §3.2 it would have refused `dyn/p1a.l4`, `teach/p11-where.l4` and `sem/p19.l4`, which answer today.
- The R1 amendment, listed as assumed in version 2, became card B6, because R1 is Meng's own ruling.
- §3.1's claim that the input in the type removes the cause of #1119 and #1121 was narrowed: each needs a further rule of §3.2.
- §3.1's citation of `sem/p23.l4` was corrected: it shows a hand-written twin binding an ordinary input by position, not a discharged one.
- #951 was re-run instead of being dropped on a reviewer's word (§2); field opening got a rule (§3.2), because #982 is in the bar.
- #992, #1086 and #1117, which version 2's table left out, were listed.

**Version 3, after its re-check by `sem` and `dyn`:**

- §3.1's "it happens before type checking" was wrong: needs depend on resolution, and bodies are inferred in declaration order, so the needs are a fixpoint after the bodies are checked, run inside the checker and recorded in the interface, and sit beside the type, not in `Fun`; §8 item 1 now says which pass is deleted (`sem v3-3`).
- The root refusal now refuses only what the value's type cannot place, because as first written it refused `sem/v4.l4`, which answers 5 today; it applies at any `WITH`, at a pun and at an `@export` (`sem v3-1`, `sem v3-2`).
- #1119's `adder 5` was said to work and has no core form under trailing fills alone; §3.2 names the two rules that give it one (`sem v3-4`).
- `p2b` under B1-c is refused at the directive as written, not `FALSE`; the red team's first report made the same slip (`dyn v3-2`).
- `teach/p11-where.l4` under B1-c is refused at the directive as written, for `p2b`'s reason; §12's row said −5, which holds only once the root drops its `WITH` (found by the independent trace of the rulings bench's examples, 2026-11-30).
- The rename hazard at the request boundary (`dyn v3-1`) turned out to be guarded already, by W3's refusal of an unknown key where a default was filled; §8 item 5 now asks that the guard hold across `IMPORT`, and version 3's first text, which called `l4 batch`'s ignoring of a key with no default filled a defect, was wrong and is withdrawn (§3.5, §13).
- An `@export` whose rule needs two declarations of one spelling is refused whatever their types, as today (`parent/v4export.l4`, a `NUMBER` and a `BOOLEAN` `foo`, is refused by `l4 batch`); only a `WITH` is told apart by the value's type.
- A `WITH` naming only needs moved from the assumed rules into card B6, because it is a partly named call; the self-supplying pun is refused rather than warned about; the status header and §1 now say that the read-set fixpoint survives, moved into the checker, and card B5 says that the amendment reads the bar that way.
- New assumed rules, each today's behaviour or a gap the re-check found: locals carry no needs; field opening keeps today's rank; a self-supplying pun is refused; the left side of a `WITH` is looked up among the callee's needs; identity is stable across modules (`dyn v3-4` to `v3-6`, `sem v3-5`, `sem v3-6`).
- B7-a now carries the condition that the warning can be answered (`dyn v3-6`).
- "An edit elsewhere cannot redirect a fill" gained "except by a `WITH` written on the path"; the puns that the relayed sources do not cover are marked as recollection (`dyn`, §5).

---

## 12. Version 3 traced through the probes

"Today" is re-run by the parent session on the snapshot build (2026-11-30); the version 2 and version 3 columns are readings of each version's rules, not runs.
B-options in the version 3 column are the recommended defaults (B1-a, B7-a) unless stated.

| probe                                                                        | today                                                                  | version 2                             | version 3                                                                                                                                                                        |
| ---------------------------------------------------------------------------- | ---------------------------------------------------------------------- | ------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `dyn/p1a.l4`, two sections' `threshold`                                      | `FALSE`                                                                | check error (near miss)               | `FALSE`; whether a near-miss warning fires depends on B7's answer                                                                                                                |
| `sem/p17.l4`, `usesK WITH limit IS 2` (caller in another section)            | 4                                                                      | check error (no `limit`)              | 4                                                                                                                                                                                |
| `sem/p17.l4`, `usesK` with nothing supplied                                  | stops: needs `limit`                                                   | check error                           | stops: needs `limit`                                                                                                                                                             |
| `sem/p1.l4`, `the mid reader WITH dl IS 9`                                   | 100                                                                    | refused: `the mid reader` has no `dl` | 100                                                                                                                                                                              |
| `sem/p19.l4`, nested `x`, `#EVAL b`                                          | 12                                                                     | check error (near miss)               | 12; whether a near-miss warning fires depends on B7's answer                                                                                                                     |
| `sem/v1.l4`, nested same-typed `x`, `#EVAL b WITH x IS 5`                    | refused: `ambiguous-root-binders`                                      | refused                               | refused: the value's type cannot place it                                                                                                                                        |
| `sem/v4.l4`, `foo` a NUMBER and a BOOLEAN, `both WITH foo IS TRUE, foo IS 4` | 5; `bar WITH foo IS 1` is 3                                            | not traced                            | 5 and 3; version 3's first text refused both                                                                                                                                     |
| `sem/v2.l4`, `@export` whose rule needs two same-typed `x`                   | refused by `l4 batch`                                                  | not traced                            | refused at the export                                                                                                                                                            |
| `sem/p14.l4`, own input's opened field against a heading input               | 50                                                                     | not traced                            | 50                                                                                                                                                                               |
| `dyn/v3a.l4`, `WITH rate IS 5` on a `WHERE` local                            | refused: `unread-implicit-supply`                                      | not traced                            | refused: locals carry no needs                                                                                                                                                   |
| `dyn/v3c.l4`, `(reader WITH rate IS 5) PLUS reader`, root 100                | 6; 105                                                                 | not traced                            | 6; 105                                                                                                                                                                           |
| `dyn/v3d.l4`, pun left behind by renaming the binder to `member`             | `TRUE`, silently                                                       | not traced                            | refused: the pun supplies `applicant` with itself                                                                                                                                |
| `teach/p11-where.l4`, `WHERE the fee` below a call                           | 40                                                                     | check error (near miss)               | 40, with a near-miss warning; under B1-c refused as written, because the rule no longer needs `the fee` and the root's `WITH` is an unread supply, and −5 once the root drops it |
| `teach/p8d-with.l4`, two `p`s, `WITH p IS 1`                                 | refused: `ambiguous-root-binders`                                      | refused (near miss)                   | refused: the value's type cannot place it                                                                                                                                        |
| `dyn/p2b.l4`, lambda binder `applicant`, root supplies `alice`               | `TRUE`                                                                 | check error (near miss)               | `TRUE`, with a near-miss warning; under B1-c refused as written, `FALSE` once the root drops `applicant`                                                                         |
| `tools/p3`, `@export` outside the heading, row supplies `the rate` 0.5       | 101 (the `tools` reviewer's run)                                       | 11 (default taken silently)           | 101                                                                                                                                                                              |
| `l4 batch` row with an unknown key                                           | refused where a default was filled; ignored, by design, where none was | unchanged                             | unchanged, with a need's default counting as filled (§8 item 5)                                                                                                                  |

The `sem` and `dyn` reviewers checked the rows from their own probes against their runs and readings; the `sem` re-check found them correct, and the `dyn` re-check corrected the `p2b` row.
**Outstanding:** the `named`, `corpus`, `tools` and `teach` reviewers have not seen version 3, and the `tools/p3` row's "today" is that reviewer's run, not re-run here.

---

## 13. Current-tree defects found on the way

Found while checking this proposal, independent of it, and not filed (filing is an outward action and needs Meng's word):

- An `@export` over two section inputs of one spelling and different types is refused by `l4 batch` with `check/duplicate-name`, "All fields of a record type must have distinct names", about a record `InputArgs` that the author never wrote, beside `check/ambiguous-implicit-supply` (`parent/v4export.l4`, 2026-11-30); the refusal is right, and the first message is about the tool's own construction.
- `l4 batch --validate-only` reports `"errors":[]` for #951's row, which the run then refuses for missing fields inside a record input (`plan.…`) (§2); the documentation says it "checks that every fact the rules need is in the case" (`doc/tutorials/getting-started/l4-cli.md:668`) and does not say whether that reaches inside a record, so whether this is a defect or an unstated limit is not settled here.
- The WASM lowering treats every named application as a record construction (`Lower.hs:2097`; the `tools` reviewer's reading, not run).
