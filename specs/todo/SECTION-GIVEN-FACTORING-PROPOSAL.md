# Section `GIVEN` as factoring, props as filling: a proposal

**Status:** proposed, not landed (2026-11-30), version 2.
Nothing here is built.
Version 1 (commit e9f22290b) was red-teamed the same day by six independent reviewers; §10 records what they found and §11 what that changed.
It would become true when the two layers of §3 are implemented in the type checker, the post-check pass `L4.Discharge` and the evaluator's run-time workarounds of §4 are deleted, and the acceptance bar of §8, as Meng rules it, is met.
The decisions only Meng can make are in §6; nothing marked "assumed" there is ruled.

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
- "Maybe we should have designed the language to be named-parameters and not positional, from the beginning." §3.5 reports what the red team found.
- "If we need to revisit rulings as part of making this design work, I'm very open to that. We can treat all the work that has been done to date as basically an exploration — 'plan to throw one away'."
  So the rulings cited below are evidence, each with the measurement or witness that decided it, and **not constraints on this design**.
  Where this proposal departs from one, it says which and why; a departure is ruled only when Meng rules it.

**Acceptance bar, accepted by Meng 2026-11-30 (in conversation, option "That test, then decide").**
Put each rule's section inputs into its checked type, delete the evaluator's run-time guessing, and then all open section-`GIVEN` issues plus hand-threaded parity cases pass (the same program with the parameters written by hand gives the same answer).
If that cannot be met, section `GIVEN` is deprecated.
The red team found the bar cannot be met as worded and proposes amendments (§8, card B5); the bar as accepted stands until Meng rules on them.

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
| an imported `ASSUME` of an enumeration type reaching a `CONSIDER` (not a section `GIVEN` in this tree)         | #951                 | open                                  |
| documentation stale                                                                                            | #990                 | open                                  |

#951's input is an `ASSUME` at `canon/us/regcf/regcf.l4:494` (red team `sem`), so this proposal does not fix it.
The rule this proposal carries from the third row into every part of the design: **a fill is resolved by the identity of a declaration, never by spelling.**

---

## 3. The proposal: two layers

### 3.1 Layer 1 — a section `GIVEN` is factoring

A `GIVEN` under a section heading declares an input once for every definition in its reach, as if each had written it.
That is the algebra Meng named: `p·f + p·g = p·(f + g)`.

```l4
§ `1. Issuer eligibility`
    GIVEN issuer IS AN IssuerProfile

GIVETH A BOOLEAN
`is a reporting company` MEANS issuer's `files reports`

GIVETH A BOOLEAN
`is disqualified` MEANS issuer's `a disqualifying event`
```

Both rules take `issuer`; neither writes it.
There is no plain-L4 spelling of the factored form, because a rule's own `GIVEN` cannot today be marked keyword-only (red team `teach-5`, `sem-5`); the expansion is a statement about types, not a rewrite a learner can type.

**It happens before type checking, and the result is the rule's type.**
Hover, the export schema, the module interface an importer reads, the printers and every backend see one signature.
Nothing is appended afterwards, so there is no second arity for anyone to guess at.
Because the input is in the type, it crosses `IMPORT` with the rule, which removes the cause of #1115, #1118, #1119 and #1121.
It does **not** by itself deliver R-X3 at an `@export` (§3.3).

**Each factored copy is marked** with the declaration it came from (a `FactoredFrom` annotation carrying the declaration's identity).
The fill rule of §3.2 needs it, and so do the document renderer, which today says "The following are taken as given" from the section's `GIVEN` (`Export/Document.hs:300`, `:942-947`; red team `tools-8`), and NLG.

**Position: section inputs are keyword-only, which is already ruled.**
R1 (2026-09-04, §11.2): "Implicits are keyword-only: at a positional site they flow or default."
U1 (2026-11-17, `TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2): "a section input flows, or takes its default, at either kind of call."
So a section input is never written positionally, and the teaching line is "a rule's own facts by position, a heading's facts by name".
Keyword-only has to become a property of the core function type (`Fun`), which it is not today: `f 2 4` binds a discharged input by position on the current tree (red team `sem-5`, probe `p23`).
R1's "entirely positional or entirely named" is amended so that a call may give its own inputs by position and a heading's inputs by name, `bump 3 WITH the rate IS 5`, as Python, OCaml and Swift allow; today that is `parse/unexpected-WITH` (red team `teach-7`).
The rejection of the mixed grammar in `PROPS-REDTEAM-2026-09-03.md` §5 item 7 rested on its never having been live code; under this proposal it is the shape every override takes.

**Reach (card B2).**
Version 1 said the input reaches the section and its subsections.
That is `§`-subtree scoping, which `PROPS-REDTEAM-2026-09-03.md` §5 item 2 rejected because statutes put interpretation sections beside the provisions they govern, and its witness is in the tree: `legal/british-citizen-act.l4:3-8` declares inputs under `§§ Assumptions` that are read at `:117-121` under the sibling `§§ Expanded version`; `legal/promissory-note.l4:226` is read at `:300` under a sibling heading (red team `sem-2`, `teach-4`, `corpus-6`, `tools-7`).
Statutes say the reach in words: "In this Act", "For the purposes of section 7" (Bribery Act 2010 s 8(1), quoted by red team `teach`).
Three readings, for Meng:

- **B2-a, the heading it is written under.** Subtree only; an input that governs the whole Act is written on the Act's heading. Simplest to teach; the encoding stops mirroring where the statute put its interpretation section; the two `legal/` files move their `GIVEN`s up.
- **B2-b, a stated reach.** The `GIVEN` may name the headings it applies to, as a drafter does ("for the purposes of §§ 7 and 8"); without a clause it reaches its own heading's subtree. Mirrors the statute; one more construct.
- **B2-c, the module.** Any definition that reads the name takes the input, as today; this keeps a read-set as the rule for who takes what, which version 1 claimed to retire.

**Unread inputs are dropped (assumed, not ruled; F4).**
Factoring every input onto every definition in reach would give 26% of canon rules that have inputs, and 30% of commons, an input they never read, including 13 canon and 87 commons `@export`s (red team `corpus-2`, counting each file's most common input as if factored to its own section).
Demanding those at an export or a root is a schema change with no meaning and a placeholder hazard.
So the elaborated signature keeps a factored input only where the definition reads it, directly or through a fill (§3.2).
That is a read-set, and version 1's sentence that the proposal "retires `R(f)`" was false: the read-set stays, as a computed property of the elaborated signature and the basis of the export schema, not as the rule for who may see a name.
Three reviewers recommended dropping (`corpus`, `tools`, `teach`) and one making the input optional when unread with the read-set kept (`sem`); none recommended "demanded".

**Directives are inside the reach (assumed, not ruled).**
Version 1 excluded `#EVAL` and `#ASSERT`, which leaves a bare section input in an `#ASSERT` unbound and breaks `l4 prove`: 16 of its 17 fixtures use a section `GIVEN`, and `doc/concepts/reviewing/proving-assertions.md:13` teaches the idiom (red team `tools-1`).
A directive under a heading closes over that heading's inputs: `l4 prove` reads it as "for every value", `l4 run` gives today's answer, evaluating lazily and reporting an input it needs and was not given (red team `sem-8`; three `ok/` goldens pin that text).
"Assumed term" survives as "not supplied at the root", which is what it means today (`Discharge.hs` header).

**Computed fields (assumed, not ruled).**
A computed record field may read a section input today (`sem/p4.l4`; `Discharge.hs:351-353`), so a projection `p's adult` is a fill site and elaborates to an application, as today (red team `sem-9`).

**Restatement (card B3).**
A rule whose own `GIVEN` names an input already in reach: an error (R2, recommended by `sem`, `dyn`, `teach`), or the same input at the same type and an error at a different one (recommended by `tools`, because `l4 batch` re-prints and re-checks a module, `Batch.hs:357-361`, and by `corpus`, because adopting a section `GIVEN` over existing rules would otherwise force deleting the line from 819 canon rules for each file's most common input alone).

### 3.2 Layer 2 — props are filling, by declaration, at check time

**The rule (assumed as the default; card B1 decides how far it reaches).**
At every use of a rule, each keyword-only input the use does not supply is filled, at check time, from the caller's input **that is a copy of the same declaration**.
Same declaration means same `FactoredFrom` identity, never same spelling.
Inside one heading, every call between its rules fills its shared inputs with nothing written: that is the whole of the prop-drilling cure for rules that sit together.

**A near miss is an error.**
If the caller has a name in scope spelled like the unsupplied input but it is a different declaration, the use is a check error that names both and suggests `WITH issuer` (below); it never falls through to the input's `TYPICALLY`.
That is what makes two headings' same-named inputs stay two (red team `sem-1`, `dyn-1`, `teach-1`: version 1's fill-by-spelling turned `dyn/p1a.l4`'s `FALSE` into `TRUE`; the parent session re-ran that probe on the snapshot build and got `FALSE` today).
`TYPICALLY` fills only when nothing in scope has the input's spelling.

**Everything else is written, in one word: the pun.**
`WITH issuer` means `WITH issuer IS issuer`: the input named `issuer` takes the `issuer` in scope at the call, whatever it is, a caller's own `GIVEN`, a `LET` or `WHERE` local, a quantifier or lambda binder, an opened field.
It is type-checked like any `WITH`; a mismatch is an error, not a reason to look further out (red team `dyn-5`, `sem-7`).
This is OCaml's `~issuer`, JavaScript's `{ issuer }`, Rust's field-init shorthand and Haskell's `NamedFieldPuns`: the name is written at the call, so the source of the value is on the printed page, in a diff and in `l4 render`, which an inlay hint is not (red team `teach-3`).

**Card B1 is whether to go further** and fill unwritten, from the caller's own `GIVEN`s, locals and binders, by spelling, as React props do and as Meng leans.
The corpus evidence for it is strong for programs as written: such a fill would pass the value the call passes today in 99.1% of canon slots and 97.3% of commons, 202 of 202 `WHERE`/`LET` locals with a readable type, and 153 of 154 binders (red team `corpus`).
The evidence against it is about programs under edit: alpha-renaming a lambda binder or a `WHERE` local changes the answer with exit 0 (`dyn/p2b.l4`: `TRUE` today, `FALSE` under unwritten fill, `TRUE` again after renaming the binder), a `WHERE` line below a call reaches into the callee (`teach/p11`: 40 today, −5), and no system in §5's table has either property (red team `dyn-2`, `teach-3`).
A middle option is a single marker at the call that opts the whole call into scope filling, as Haskell's `RecordWildCards` does with `{..}`; the call then shows that it depends on names in scope, without listing them.

**The filled argument is written into the elaborated call, positionally, with a mark.**
After checking, a fill is an ordinary positional argument carrying a `Filled` mark (by declaration, by pun, or by default), not a named application.
Catala, OpenFisca, Docassemble and Blawx refuse named application and DMN reports blocking problems on it, and the WASM lowering treats every named application as a record (`jl4-mlir`, `Lower.hs:2097`, read, not run); positional fills fix Catala outright (red team `tools-3`).
The renderer, NLG and printer drop or show the mark as W4's `DefaultFill` already is (`Nlg.hs:978-983`, `Print.hs:1048-1061`).

**A rule used as a value** (passed to `EVERY`, returned, an argument): its heading inputs are filled at the use by the rule above; its own positional inputs remain a function, elaborated as a lambda over them (fork F6; red team `tools-3`, `sem-5`; this is the shape of #1119's `adder`).

**No upward inference.**
A use that cannot be filled is an error at the use.
A caller never acquires an input because a callee needs one, except as B2-c would rule for reach.
A misspelt name is still an error and never a request parameter (`PROPS-REDTEAM-2026-09-03.md` §5 item 6).

### 3.3 The `IMPORT` and `@export` boundaries

The input in the type is necessary for R-X3 and not sufficient.
With no upward inference, an `@export` in an importer that calls a library rule with a defaulted heading input would quietly take the library's `TYPICALLY`, where today `export-refused.l4` and `chain-refused.l4` refuse loudly; a hand-written twin under `l4 batch` answered 5 for a row that supplied the rate 0.5, with status success, under hard presumption too (red team `tools-2`, `tools-5`).
Two causes, two repairs, both assumed, not ruled:

1. **A default taken at a boundary is visible.** A `TYPICALLY` fill on a path from an `@export`, or across an `IMPORT`, is either a check error or an input of the export's schema, marked defaulted; and the hard-presumption switch withdraws check-time default fills as it withdraws root ones today, which re-rules T4b (`EvaluateLazy.hs:127-137`).
2. **`l4 batch` and `jl4-service` refuse a request key the export does not take.** Today they ignore it when no default was taken (`Batch.hs:705-723`; the service by code reading), so a misspelt or stale field is dropped with exit 0. This is a defect of the current tree independent of this proposal, and is not yet filed.

R-X3 should then be re-ruled against this design: the importer reaches an imported rule's heading input by `WITH` or by the pun, and the export lists it.

### 3.4 Prop drilling, before and after

Today, without section `GIVEN`, a value used three calls down is a parameter of every rule in between and an argument at every call.
Under this proposal, rules under one heading with `GIVEN issuer IS AN IssuerProfile` take `issuer` by factoring, and every call between them is filled by declaration with nothing written.
A call from elsewhere writes `WITH issuer`.
A call that means a different issuer says so: `` `is disqualified` WITH issuer IS `the intermediary's affiliate` ``.

### 3.5 Named-only calling: not pursued here

Meng asked whether L4 should have been named-only from the start.
The red team's answer, which this version adopts as a finding, not a ruling:

- **Positional application cannot be withdrawn**, because function types carry no input names: the parser always records none (`Parser.hs:2133-2138`), `FUNCTION FROM x IS A NUMBER …` is a parse error, and every prelude combinator calls its function input by position (`prelude.l4:45`, `:103`, `:115`, `:250`). Named-only could only cover calling a rule by its own name, which is where Swift ended up (SE-0111) (red team `named-1`).
- **Named-only filling would make two loud errors silent**: a rule passed as a value takes whatever its input's name finds in scope (an asymmetric relation flipped in `named/pA-asym.l4`; a real site of that shape is `british-citizen-act.l4:152`), and a recursive call that omits an argument passes the current value (0 instead of 600 in `named/pB-recursion.l4`; the tree has 203 self-calls, 71 mixing a changed and an unchanged argument) (red team `named-2`, `named-3`, `dyn-4`).
- **Mixfix calls are positional**, not a form of named application; version 1 had this backwards (red team `named-6`).
- **The corpus calls rules positionally**: about 99% of rule calls; 137 named rule calls in the four groups measured and none in canon; 8,766 positional rule calls in canon alone. The "thousand `WITH` sites" R1 cites are nearly all record constructions. Canon's working named style is a rule taking one record built by name (red team `named-7`, `corpus-4`).

None of the cited systems keeps argument names through a function value and also accepts a function whose names differ (red team `named`, §3a).
Named-only calling, if wanted, is a separate proposal that starts by giving function types named inputs; filling must not follow from it (card B4).

---

## 4. What it deletes, and what it keeps

If built as proposed, these go:

- `jl4-core/src/L4/Discharge.hs` as a pass after checking: factoring is a desugaring before checking, and filling is part of checking an application.
- `dischargedImportClosure`, the under-applied fallback in `matchGivens'`, and `autoApplyDischargedImport`, at every call site listed in §2.
- `CheckEnv.importedImplicitReaders`, `CheckResult.implicitReaders` and the `ImplicitCrossesImport` refusal (`IMPLICIT-PROPS-DESIGN.md` §11.19), replaced by §3.3.
- The split in which the non-Haskell backends see an undischarged module (R10).
- The 0-ary `ASSUME` placeholder that `desugarSectionGivens` prepends (`Desugar.hs:958`), replaced by the directive's closure over its heading's inputs (§3.1).

These stay, moved or re-stated:

- The read-set, as a computed property of the elaborated signature (§3.1).
- The five post-check errors the pass computes today (`UnreadImplicitSupply`, `AmbiguousImplicitSupply`, `MisdeliveredImplicitSupply`, `AmbiguousRootBinders`, the export refusal; `TypeCheck.hs:331-369`) are each re-derived in checking or retired with a reason; `unread-implicit-supply` in particular must survive, or a `WITH` that does nothing becomes silent (red team `sem-10`).
- `Batch.hs:99` and `jl4-service/src/Backend/Jl4.hs:48` import `readSets` and `sectionBinders` today; both move to the elaborated signature.
- The presumption switch (`Discharge.hs:246-252`) becomes a switch over `Filled`-by-default marks.

Size, by the `tools` reviewer's estimate and as an order of magnitude only: 3,000 to 5,000 lines over about 30 files.

---

## 5. The objection: every language that had dynamic scoping gave it up

The objection is the right one to press, and version 1's answer survived only in part.

**What was given up is dynamic binding of free variables at run time.**
LISP 1.5 and early Emacs Lisp looked up a free variable in a function body in whatever binding was most recent on the call stack; the costs were a function whose meaning depended on its caller (Moses, "The function of FUNCTION in LISP", MIT AIM-199, 1970), capture of a callee's private names, nothing checkable before running, and breakage under closures and laziness.
Common Lisp kept it for variables declared `special`, by convention spelled with earmuffs so that "you'll never accidentally use a dynamic binding where you intend to establish a lexical binding" (Seibel, _Practical Common Lisp_, ch. 6).
Emacs Lisp files still default to dynamic binding unless they declare `lexical-binding`, and Emacs 30's compiler warns when they do not ("Lexical binding avoids some name conflicts and allows the compiler to detect more mistakes", `etc/NEWS.30`).
Perl: "In general, you should be using my instead of local, because it's faster and safer" (`perlsub`).
`PROPS-REDTEAM-2026-09-03.md` §5 item 1 records the L4-specific version: dynamic binding "does not survive call-by-need".
Quotations in this section are as fetched by the red team's research helper and relayed (`section-given-redteam-2026-11-30/dyn-primary-sources.md`); the parent session did not re-fetch them.

**What languages keep adopting is static argument inference, and every successful form of it is marked.**

| system                                                       | what it fills                       | from what                            | how it is marked                                         |
| ------------------------------------------------------------ | ----------------------------------- | ------------------------------------ | -------------------------------------------------------- |
| Haskell type classes                                         | a dictionary                        | instances                            | by type; the constraint is in the signature              |
| GHC `ImplicitParams`                                         | `?x`                                | the caller's `?x`, or `let ?x`       | a sigil at both ends                                     |
| Scala 3 `using` / `given`                                    | parameters marked `using`           | `given`s in scope                    | `using` at the declaration, `given` at the source        |
| Kotlin context parameters                                    | a `context(...)` clause             | the caller's context                 | by type; the clause at the declaration                   |
| Coq `Section`/`Variable`, Lean `variable`                    | section variables                   | (abstracted into each definition)    | declaration factoring; layer 1's model                   |
| OCaml labelled arguments, Haskell `NamedFieldPuns`, JS `{x}` | a labelled argument or field        | the variable of that name at the use | the name written at the use: the pun of §3.2             |
| Haskell `RecordWildCards`                                    | all fields of a record              | variables of those names in scope    | `{..}` at the use: B1's middle option                    |
| Nix `callPackage`                                            | a function's named formal arguments | a package set                        | by name, from one designated set; a missing name is loud |

And the cautionary rows, each a by-name or ambient fill that was walked back:

- **AngularJS** injected services into a function by its argument names; "this method will not work with JavaScript minifiers/obfuscators because of how they rename parameters", and its strict mode "throws an error whenever a service tries to use implicit annotations" (AngularJS 1.8 developer guide, dependency injection).
  That is the rename hazard of unwritten fill by spelling, in production.
- **Kotlin** replaced context receivers with context parameters; KEEP-0367: "One of the main objections to the previous design was the potential scope pollution … It becomes much harder to establish where a certain member is coming from."
- **Scala 3** redesigned Scala 2's implicits because they were "easily over-used and mis-used" and "failed implicit searches often give very unspecific error messages".
- **GHC `ImplicitParams`**: "Adding a type signature dramatically changes the result! This is a rather counter-intuitive phenomenon" (GHC User's Guide).

**Where this version stands against the objection.**
Layer 1 is Coq's and Lean's section variables, a static factoring of declarations, and is not dynamic in any sense.
Fill by declaration identity is the same thing seen from the call: the callee's input and the caller's are one declaration, so a fill is not a coincidence of names and an edit elsewhere cannot redirect it.
The pun is the marked, by-name fill that OCaml, Haskell, JavaScript and Rust all kept.
Unwritten fill by spelling from ordinary inputs, locals and binders (B1's furthest option) has no precedent in the table, and it is the one form the red team showed changing answers under alpha-renaming; it is what would have to survive the objection, and the evidence for it is that the corpus as written would mostly fill correctly.

**The L4-specific argument for names** still stands in part.
Statutes are drafted under a presumption of consistent expression (Bennion, s 21.3 as cited in `PROPS-REDTEAM-2026-09-03.md` §2.3; the red team could not verify the section number, and nor has this session), and for inputs of declared types a by-name fill would be wrong in 0.1% of canon slots and 0.4% of commons (red team `corpus`).
It fails where names are short and types primitive: in commons, 51 of the 152 slots with a one- or two-letter input of primitive type would misfill (34%), against at most 1% otherwise (red team `corpus-3`), and statutes themselves link a reused letter across sections only in words (Bribery Act 2010 s 7(3), s 8(1); red team `teach-1`).

---

## 6. Decisions

**For Meng (proposed as a bench, not yet built):**

| card | question                                                                                                                                                 | recommendation from the red team                                                                                   |
| ---- | -------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| B1   | How far filling reaches: by declaration only, plus the pun; or also a whole-call marker (`{..}`-style); or also unwritten fill by spelling (R2 reopened) | declaration plus pun (`sem`, `dyn`, `teach`, `tools`); unwritten fill from `GIVEN`s, locals and binders (`corpus`) |
| B2   | Reach of a section `GIVEN`: its heading (B2-a), a stated reach (B2-b), or the module (B2-c)                                                              | split; the witness is two `legal/` files and how statutes place interpretation sections                            |
| B3   | A rule's own `GIVEN` restating an input in reach: error, or the same input                                                                               | split: error (`sem`, `dyn`, `teach`); same input (`tools`, `corpus`)                                               |
| B4   | Named-only calling: drop from this proposal, or pursue separately starting from named function types                                                     | drop from this proposal (`named`, `corpus`, `dyn`)                                                                 |
| B5   | The acceptance bar of §8: amend as proposed, or keep as accepted                                                                                         | amend                                                                                                              |

**Assumed, not ruled** (each to be recorded with a reason when built, revertible alone): unread inputs dropped and the read-set kept as a computed property (F4); directives close over their heading's inputs; computed fields may read them; a near miss is an error; `TYPICALLY` fills only when nothing in scope has the input's spelling (F7); a fill's type mismatch is an error (F3); a rule used as a value keeps its positional inputs as a function (F6); fills elaborate positionally with a mark; the R1 amendment allowing positional own inputs with named heading inputs; §3.3's two boundary repairs.

---

## 7. Interactions the build must answer

Each of these is a question, not a finding: `TYPICALLY` (R8, U1–U4) and the presumption switch; deontic contracts, `WITHIN` deadlines and `HENCE` continuations reading a heading input (#1117, #1121); field opening (R5, §11.7; #982); quantifiers and lambdas (`EVERY … WHOSE` reuses field opening, and the red team's probe of it did not parse, so it is untested); recursion and mutual recursion within a heading (a fill on a self-recursive call loops until the evaluator's step limit, red team `corpus-5`); mixfix definitions; `l4 batch`, `jl4-service` and the export schema; `l4 prove`; the norm log; the non-Haskell backends; `prettyLayout` and the round-trip property; NLG and the document renderer; the LSP (inlay hints and hover provenance are new work, red team `tools-12`); Scalpel's carve of `unstable` onto `main` (positions 53–56 and 54.5 in carve data dated October and 1 November, red team `tools`, unchecked here).

---

## 8. Acceptance bar

**As accepted by Meng on 2026-11-30** (§1): each rule's section inputs in its checked type; the evaluator's run-time guessing deleted; all open section-`GIVEN` issues plus hand-threaded parity cases pass.

**Why it cannot be met as worded** (red team):

- A hand-threaded twin does not always mean the same program: field opening ranks a rule's own input differently from a heading's, so one twin answers 3 where today answers 50, and the twin of `ok/section-given-tdnr.l4` is a `duplicate-name` error (`sem-3`).
- Two of the five `legal/` files read heading inputs from a sibling heading and have no twin until B2 is ruled (`corpus-6`, `tools-7`).
- Parity of `Result:` blocks cannot see the export schema, `l4 batch` under soft and hard presumption, the service, or the backends, which is where most of the change is (`tools-4`).
- #951 is not a section-`GIVEN` defect in this tree, and #1120 becomes moot rather than fixed.

**Proposed amendment (card B5):**

1. `L4.Discharge`'s post-check pass and the evaluator workarounds of §4 are deleted, not bypassed.
2. Each open issue of §2 attributed to section `GIVEN` (#982, #1119, #1121) has a fixture under the right glob giving the answer its issue says it should; #1120 is closed as moot with the new diagnostic shown; the closed ones (#956, #960, #1000, #1115, #1118) keep theirs.
3. **Parity**, for each section-`GIVEN` fixture under `ok/` and each `legal/` file after B2's migration: a hand-threaded twin gives the same `Result:` blocks under the snapshot discipline of `CLAUDE.md` §3.2.1, and every fixture where a twin cannot mean the same is listed with the reason.
4. **Boundary parity**, for every `@export` in those files: the export schema, and `l4 batch` under soft and hard presumption on rows that supply each input, omit each input, and add an unknown key, agree with the twin.
5. **Backends**: every backend that accepts a fixture today accepts it after, and the DMN, Catala and WASM outputs of the fixtures are compared.
6. `etc/verify-branch.sh` green.

If 1–5 cannot all hold, the proposal fails and section `GIVEN` is deprecated, which reopens R0's term half (`ASSUME` has no other replacement for its term role).

---

## 9. Not decided

The cards of §6; the spelling of the pun, of B1's whole-call marker if taken, and of B2-b's stated reach if taken; whether layer 1 lands before layer 2 (red team `teach-2`: landing layer 1 alone changes some answers, because calls fall through to `TYPICALLY` until filling exists, so they should land together or layer 1 should land with explicit `WITH`s written in); migration of the 100 + 22 + 1 files of §2, most of them tests of the current mechanism; and the owners of the work in flight that a rewrite of discharge would touch (GM's list, unchecked: L4-Core #881, the TYPICALLY wave, Scalpel's carve, `l4 prove`).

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

Where the reviewers converged, version 2 adopted it: fill by declaration identity, never by spelling (`sem`, `dyn`, `teach`, `tools`); a near miss is an error (`teach`, `dyn`); the pun for everything else (`dyn`, `teach`); unread inputs not demanded and the read-set kept (`corpus`, `tools`, `teach` to drop them, `sem` to make them optional); directives inside the reach (`tools`, `sem`); positional fills with a mark (`tools`); named-only not pursued here (`named`, `corpus`, `dyn`).
Where they split, the question is a card in §6.

The reports are in `section-given-redteam-2026-11-30/` (`sem.md`, `dyn.md`, `named.md`, `corpus.md`, `tools.md`, `teach.md`), with the probes under `probes/`; the corpus reviewer's 61 MB of extracted data were not kept, and its scripts are.

---

## 11. What review changed

So that a later editor does not silently undo a repair:

- §3.1 "That is the whole meaning", and its plain-L4 expansion, were removed: there is no such spelling (`teach-5`, `sem-5`).
- §3.1's reach became card B2, because subtree reach meets `PROPS-REDTEAM` §5 item 2's live witness (`sem-2`, `teach-4`).
- §3.1 and §3.2 "retires the read-set `R(f)`" was false and was withdrawn; the read-set stays as a computed property (`corpus-2`, `tools-6`, `sem-4`).
- Directives and computed fields are inside the reach; version 1 excluded both (`tools-1`, `sem-8`, `sem-9`).
- §3.2's fill by spelling became fill by declaration identity, with a near-miss error and the pun; unwritten fill by spelling became card B1 (`sem-1`, `dyn-1`, `dyn-2`, `teach-1`, `teach-3`).
- §3.2's "an ordinary named call" became a positional argument with a `Filled` mark (`tools-3`).
- §3.3 is new: the input in the type does not deliver R-X3 at an export (`tools-2`, `tools-5`).
- §3.5's variant became a finding against pursuing it here, and its mixfix sentence was reversed (`named-1` to `named-7`, `corpus-4`, `dyn-4`).
- §4 now lists what stays as well as what goes, with the call sites §2 had missed (`sem-10`).
- §5 now says which successful systems are marked and which by-name fills were walked back (AngularJS, Kotlin context receivers), with quotations relayed from the red team's research helper.
- §8's bar was found unmeetable as worded; the amendment is card B5 and is not ruled.
