# Section `GIVEN` as factoring, props as filling: a proposal

**Status:** proposed, not landed (2026-11-30).
Nothing here is built.
It would become true when the two layers of §3 are implemented in the type checker, the post-check pass `L4.Discharge` and the evaluator's run-time workarounds of §4 are deleted, and the acceptance bar of §8 is met.
§10 records the red team of this proposal; until it is filled in, nothing below has been attacked.

**Owning documents.** The rulings this proposal would amend live in `IMPLICIT-PROPS-DESIGN.md` §11 (R0–R14, R-X1–R-X4) and `TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2 (U1).
The design they rest on is `PROPS-REDTEAM-2026-09-03.md`.
This file proposes; a ruling taken on it is recorded in `IMPLICIT-PROPS-DESIGN.md` §11, which points here.

---

## 1. Why this exists

On 2026-11-30 Meng said that section `GIVEN` was "grinding my gears" and asked whether to deprecate it and keep it off `main`.
His first choice, said the same day: "make the damn thing work, but if we can't, even if we re-envision it significantly, then we'll have to deprecate it."

Two things he said shape this proposal:

- "I like the general idea that a section GIVEN is simply an algebraic factoring out of parameters that distribute to all functions in that section."
- On the React-props behaviour that ruling R2 refused (a caller's `GIVEN` supplying a callee's input of the same name), he is "leaning towards reopen", and asked "whether we can make the section syntax orthogonal from the props passing".
  The props passing "just has to survive the objection that every language that did this dynamic stuff thought it was a bad idea."

Later the same day, two more:

- "Maybe we should have designed the language to be named-parameters and not positional, from the beginning." §3.5 takes this up as a variant.
- "If we need to revisit rulings as part of making this design work, I'm very open to that. We can treat all the work that has been done to date as basically an exploration — 'plan to throw one away'."
  So the rulings cited below (R0–R14, R-X1–R-X4, U1–U4) are evidence, each with the measurement or witness that decided it, and **not constraints on this design**.
  Where this proposal departs from one, it says which and why; a departure is ruled only when Meng rules it.

**Acceptance bar, accepted by Meng 2026-11-30 (in conversation, option "That test, then decide").**
Put each rule's section inputs into its checked type, delete the evaluator's run-time guessing, and then all open section-`GIVEN` issues plus hand-threaded parity cases pass (the same program with the parameters written by hand gives the same answer).
If that cannot be met, section `GIVEN` is deprecated.
§8 states the bar as a test.

---

## 2. What is wrong today, by cause

Measured 2026-11-30 against `origin/unstable` at `5854b575c`.

**Where it is.**
Section `GIVEN` is only on `unstable`: `origin/main` has no section field on `MkSection` and no `jl4-core/src/L4/Discharge.hs`.
Ruling R-X1 (2026-09-07, `IMPLICIT-PROPS-DESIGN.md` §11.20) holds the `unstable`→`main` wave until R-X2 and R-X3 are built; R-X2 is built, R-X3's end state is not.

**Who uses it.**
Counted as an indented `GIVEN` whose previous non-blank, non-comment line is a `§` heading, or a `GIVEN` on the heading line:
100 of 937 `.l4` files under `jl4/examples`, of which 77 are under `ok/` and `not-ok/` (tests of the feature itself) and 5 under `legal/`; none under the canon mirror; 22 of 123 under `doc/`; 1 of 10,884 in `legalese/commons` at `c70407275` (`subjects/sg/income-tax-act-1947/encodings/household-ya2026/sg-household-tests-proofs.l4`); 0 of 468 in `legalese/solutions`.

**How it works.**
The checker types each rule as written.
Afterwards `L4.Discharge` appends every section binder a rule reads, directly or through its callees, as trailing parameters (`Discharge.hs`, module header).
So the checked type and the run-time arity disagree, and the spec says why that cannot be repaired inside the current shape: "discharge appends its trailing parameters afterwards, so the type never records them" (`IMPLICIT-PROPS-DESIGN.md` §11.19).
Discharge runs per module, so an importer sees the type without the extra parameters; the evaluator then guesses whether a closure "really" has hidden parameters (`dischargedImportClosure`, `matchGivens'`, `autoApplyDischargedImport`, `jl4-core/src/L4/EvaluateLazy/Machine.hs:6086-6150`).
The six non-Haskell backends read the module from before discharge (`Discharge.hs` header; R10).

**The issues, sorted by cause.**
Fifteen issues on `smucclaw/l4-ide` match the search "section GIVEN" (7 closed, 8 open); GM's check of 2026-11-30 counts these as specific to the feature.

| cause                                                                                                                                 | issues                    | state                                 |
| ------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- | ------------------------------------- |
| the input is not in the checked type, so an importer, a function-valued result or a printer sees a different arity from the evaluator | #1115, #1118              | closed by widening the run-time guess |
|                                                                                                                                       | #1119, #1120, #1121, #951 | open                                  |
| tools see different views of one rule (batch, service, backends)                                                                      | #1000, #958               | closed                                |
| a name is matched by spelling, not by the binder's identity                                                                           | #956, #960                | closed                                |
|                                                                                                                                       | #982 (field opening)      | open                                  |
| documentation stale                                                                                                                   | #990                      | open                                  |

The first row is the one this proposal removes by construction.
The third row is hygiene that any design needs: resolve by `Unique`, never by spelling.

---

## 3. The proposal: two layers that do not depend on each other

### 3.1 Layer 1 — a section `GIVEN` is factoring

A `GIVEN` under a section heading is shorthand for writing that `GIVEN` on every value definition in the section and its subsections.
That is the whole meaning, and it is the algebra Meng named: `p·f + p·g = p·(f + g)`.

```l4
§ `1. Issuer eligibility`
    GIVEN issuer IS AN IssuerProfile

GIVETH A BOOLEAN
`is a reporting company` MEANS issuer's `files reports`

GIVETH A BOOLEAN
`is disqualified` MEANS issuer's `a disqualifying event`
```

means exactly what this means:

```l4
§ `1. Issuer eligibility`

GIVEN issuer IS AN IssuerProfile       -- keyword-only: see "Position"
GIVETH A BOOLEAN
`is a reporting company` MEANS issuer's `files reports`

GIVEN issuer IS AN IssuerProfile
GIVETH A BOOLEAN
`is disqualified` MEANS issuer's `a disqualifying event`
```

**It happens before type checking, and the result is the rule's type.**
Hover, the export schema, the module interface an importer reads, the printers and every backend see one signature.
Nothing is appended afterwards, so there is no second arity for anyone to guess at.
Because the input is in the type, it crosses `IMPORT` with the rule: R-X3's accepted end state ("the caller's value reaches the binder") holds by construction, and the refusal `ImplicitCrossesImport` has nothing left to refuse.

**Position: section inputs are keyword-only, which is already ruled.**
R1 (2026-09-04, §11.2): "Implicits are keyword-only: at a positional site they flow or default."
U1 (2026-11-17, `TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2): "a section input flows, or takes its default, at either kind of call."
So a section input is never written positionally.
In the elaborated signature it trails the rule's own inputs (R10), but no author ever counts that position; the teaching line is "a section input is never given by position: name it with `WITH`, or let it be filled (§3.2)".

**Which definitions it reaches.**
Every value definition in the section and below: `DECIDE`/`MEANS` rules, constants, contract-valued rules.
Not `DECLARE` (a type is not parameterised by a term input), not directives (`#EVAL`, `#ASSERT` are uses, not definitions).
Nested sections compose: a rule in `§§ B` under `§ A` takes `A`'s inputs and `B`'s.
A subsection that declares the same name again declares a different input that shadows the outer one for its own rules (R3's "child shadows ancestor", unchanged); two sibling sections that declare the same name declare two inputs (R3, unchanged).

**Restatement.**
A rule whose own `GIVEN` names a section input is, under factoring, a rule with that input twice.
R2 made this a check error; the factoring reading suggests instead that a restatement at the same type is the same input (idempotent: `p·p = p` for a declaration).
Fork F5.

**Unread inputs.**
Factoring gives a section input to every rule, including rules that never read it, directly or through a callee.
Inside the module that is invisible, because layer 2 fills it.
At an `@export` and at a top-level `#EVAL` it would demand a value nobody uses.
Fork F4.

### 3.2 Layer 2 — props are filling, at the call, at check time

**The rule.**
At every use of a rule, each keyword-only input the use does not supply is filled, at check time, from a name in scope at the use with the same name and the same type.
If there is none, the input's `TYPICALLY` default is used; if there is none, the use is a check error that names the input and says where it could come from.
`WITH` names an input explicitly and always wins.

Precedence, highest first: `WITH` at the use; a same-named, same-typed name in lexical scope at the use; `TYPICALLY`; error.
Whether scope should beat `TYPICALLY` is fork F7.

**The filled argument is written into the elaborated call.**
After checking, `` `is disqualified` `` used inside a rule that has `issuer` in scope is the ordinary call `` `is disqualified` WITH issuer IS issuer ``.
The evaluator, the backends and the printers see an ordinary named call; nothing about evaluation changes, and nothing is looked up at run time.
The IDE shows the fill (an inlay hint after the call, and hover on it saying where the value came from); a trace records the source line of the filling name.

**What counts as a source (fork F1, the R2 question).**

- **R2 as ruled:** only a section input of the caller, or a `WITH`.
  Under layer 1 a section input of the caller is simply one of the caller's own inputs, so a same-section call fills; a call from a rule in another section whose own `GIVEN` happens to share the name does not.
- **R2 reopened (Meng's lean):** any name lexically in scope at the use: the caller's own `GIVEN`s, its section inputs, a `WHERE`/`LET` local, a lambda or quantifier binder, a field opened from a record input.
  Measured 2026-09-04 (`PROPS-REDTEAM-2026-09-03.md` §2.3): 195 of 312 cross-section calls in the legal corpus come from a caller with a same-named `GIVEN`, and all would work unedited.

**What counts as a sink (fork F2).**
Proposed: keyword-only inputs only, which today means section inputs.
An ordinary positional `GIVEN` is never filled, so a rule passed as a value (`EVERY`, a higher-order parameter) is still a function of its positional inputs, and a bare reference never silently turns into a call.
The orthogonal generalisation is to let any rule's own `GIVEN` declare an input keyword-only, with a marker yet to be chosen, so props passing works without any section; F2 asks whether to do that now.

**No upward inference.**
A use that cannot be filled is an error at the use.
A caller never acquires an input because a callee needs one; the only ways a rule gains an input are its own `GIVEN` and its section's `GIVEN`.
So a misspelt name is still an error and never a request parameter, which is the witness of `PROPS-REDTEAM-2026-09-03.md` §5 item 6.
This also retires the read-set `R(f)` as a semantic notion: under factoring, which rules take which inputs is a fact about where they are written.

### 3.3 Why the two layers are orthogonal

- Layer 1 without layer 2 is a declaration shorthand: every call between rules of the section then has to write `WITH issuer IS issuer`, which is prop drilling again, but it is honest and it works.
- Layer 2 without layer 1 works on any rule with keyword-only inputs (fork F2's generalisation).
- Together they reproduce the original design of `IMPLICIT-PROPS-DESIGN.md` §4.1: intermediate rules carry an input because of where they are written, and no call restates it.

Each can be specified, built, taught and tested alone.

### 3.4 Prop drilling, before and after

Today, without section `GIVEN`, a value used three calls down is a parameter of every rule in between and an argument at every call.
Under this proposal, put the rules under one heading with `GIVEN issuer IS AN IssuerProfile`; the intermediate rules take `issuer` by factoring, and every call between them is filled.
A call that means a different issuer says so: `` `is disqualified` WITH issuer IS `the intermediary's affiliate` ``.

### 3.5 Variant: every input is named

Meng, 2026-11-30: "maybe we should have designed the language to be named-parameters and not positional, from the beginning."
Under that variant every input of every rule is keyword-only, and positional application is either withdrawn or kept as sugar in a few places (fork F8).

What it changes in the proposal:

- **Orthogonality becomes complete.**
  F2 disappears: every input is a sink, because every input is keyword-only.
  Section `GIVEN` is then purely factoring of declarations, and filling is purely a property of calls, with no special status for section inputs anywhere.
- **The value-versus-call question (F6) becomes central**, because there is no positional remainder to leave a rule a function of.
  One reading: a use of a rule fills what it can from scope and is a value of whatever is left unfilled, a function of the remaining named inputs; another: a use is a call, and passing a rule as a value needs an explicit form.
- **Binders fill by name.**
  A quantifier or lambda binder is a name in scope, so in "every `applicant` in the household is eligible" the binder `applicant` fills `is eligible`'s input `applicant` with no lambda written.
  This is the case R2's text calls "the residual price" (`PROPS-REDTEAM-2026-09-03.md` §2.3, last paragraph), turned into the common case; whether it is also a new hazard is a red-team question.
- **Mixfix names already carry their argument names** (`` `the issuer` `is eligible for` `the offering` ``, `CLAUDE.md` §3.2.2), as Smalltalk and Objective-C keyword selectors do; how they relate to named inputs is open.
- **Operators** (`PLUS`, `AND`, comparisons) stay positional; the variant is about rules.

Prior art for named-only calling: Smalltalk and Objective-C keyword messages; Swift argument labels (required by default); Nix functions over attribute sets (`{ stdenv, fetchurl }: …`), which `callPackage` fills by name; Python keyword-only parameters; Ada named association (optional there).

Cost, unmeasured: every positional call in the corpus is a migration site; R1 measured "on the order of a thousand all-named `WITH` sites" and positional calls are the majority (`is adult`: one `WITH` site, fourteen positional; `IMPLICIT-PROPS-DESIGN.md` §11.2).

---

## 4. What it deletes

If built as proposed, these go:

- `jl4-core/src/L4/Discharge.hs` as a pass after checking; factoring is a desugaring before checking, and filling is part of checking an application.
- `dischargedImportClosure`, the under-applied fallback in `matchGivens'`, and `autoApplyDischargedImport` (`Machine.hs:6086-6150`).
- `CheckEnv.importedImplicitReaders`, `CheckResult.implicitReaders` and the `ImplicitCrossesImport` refusal (`IMPLICIT-PROPS-DESIGN.md` §11.19).
- The split in which the six non-Haskell backends see an undischarged module (R10): they see the elaborated module, where a section input is a parameter and a fill is a named argument.
- The 0-ary `ASSUME` placeholder that `desugarSectionGivens` prepends today (`Desugar.hs:958`).

Whether each deletion is safe is a question for the red team (§10) and the build, not a claim of this document.

---

## 5. The objection: every language that had dynamic scoping gave it up

The objection is the right one to press, and it is true of what those languages gave up.

**What was given up is dynamic binding of free variables, at run time.**
LISP 1.5 and early Emacs Lisp looked up a free variable in a function body in whatever binding was most recent on the call stack.
The costs were: a function's meaning depended on who called it (the funarg problem); a callee's private variable names could capture a caller's; nothing could be checked before running; closures and laziness broke, because "most recent binding" depends on when a thunk is forced.
Common Lisp kept it only for variables declared `special`; Emacs Lisp moved to lexical binding; Perl taught `my` over `local`; Scheme was lexical from the start.
`PROPS-REDTEAM-2026-09-03.md` §5 item 1 records the L4-specific version: dynamic binding "does not survive call-by-need".

**What languages keep adopting is static, declared, call-site argument inference.**

| system                                         | what it fills                         | from what                                                                | how                          |
| ---------------------------------------------- | ------------------------------------- | ------------------------------------------------------------------------ | ---------------------------- |
| Haskell type classes                           | a dictionary argument                 | instances in scope                                                       | by type, at check time       |
| GHC `ImplicitParams` (Lewis et al., POPL 2000) | a `?x` constraint in the type         | the caller's own `?x`, or `let ?x`                                       | by name, at check time       |
| Scala 3 `using` / `given`                      | parameters marked `using`             | `given`s in lexical scope, including the caller's own `using` parameters | by type, at check time       |
| Kotlin context parameters                      | parameters in a `context(...)` clause | the caller's context                                                     | by type, at check time       |
| Lean 4 `variable`, Coq `Section`/`Variable`    | section variables                     | — (abstracted into each definition)                                      | declaration factoring        |
| Nix `callPackage`                              | a function's named formal arguments   | a package set                                                            | by name, at call time        |
| OCaml labelled arguments                       | `~x`                                  | the variable `x` at the call                                             | by name, written at the call |

This proposal is in the second family, not the first:
the callee's body has no free variable (its input is in its own signature, by layer 1), so the callee means the same thing wherever it is called; only the argument at the call is inferred; inference is at check time, from the call's lexical scope, and the result is written into the call.
The rows of the first family's failures do not arise: no run-time lookup (so laziness is unaffected), no capture of a callee's private names (only declared, keyword-only inputs are sinks), no unchecked programs (an unfilled input is a check error).

**Where it goes further than the prior art, and so where the risk is.**

1. It fills **by name**, as GHC `?x` and Nix do, where Scala and Kotlin fill by type.
   GHC marks the name with a sigil at both ends; this proposal does not.
2. If F1 reopens R2, its **sources include ordinary inputs and locals**, where Scala's sources are declared `given`s and GHC's are `?x` bindings.
   That is the React-props behaviour, and it is exactly what makes a coincidence of names a binding: rename a caller's `issuer` and a same-named outer name, if there is one, fills instead, silently.

**The L4-specific argument for filling by name.**
Statutes are drafted under the presumption of consistent expression: the same expression is taken to mean the same thing throughout the instrument (Bennion on Statutory Interpretation, s 21.3, cited in `PROPS-REDTEAM-2026-09-03.md` §2.3), and "for the purposes of this Part, 'issuer' means …" is how drafters scope a name.
The corpus house style names an input after what it holds.
So in L4 a shared name is usually a shared referent, which is not true of general-purpose code.
The red team must test this against the corpus, not accept it (§10).

**Mitigations on the table** (none ruled):
require name and type to match (fork F3); show every fill in the IDE and the trace; warn when a fill's source is a local or a lambda binder rather than a `GIVEN` (the closest analogue of Scala 3 refusing to infer from arbitrary values); warn when the filling name shadows a farther name of the same type, which is the rename hazard above.

---

## 6. Forks

| id  | question                                                                                                              | proposed default                                                           |
| --- | --------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------- |
| F1  | Sources: section inputs only (R2 as ruled), or any name in scope (R2 reopened)?                                       | Meng's lean is reopen; red team to attack                                  |
| F2  | Sinks: section inputs only, or also a rule's own `GIVEN` marked keyword-only?                                         | section inputs now; the marker as a later, separable step                  |
| F3  | Match by name, or by name and type?                                                                                   | name and type                                                              |
| F4  | An input a rule never reads, at an `@export` or top-level `#EVAL`: demanded, optional, or dropped from the signature? | open                                                                       |
| F5  | A rule's own `GIVEN` restating a section input: error (R2) or the same input?                                         | open                                                                       |
| F6  | Does filling apply where a rule is used as a value, not called (passed to `EVERY`, returned)?                         | yes for keyword-only inputs, at the use; positional inputs stay a function |
| F7  | Does a name in scope beat the input's `TYPICALLY` default?                                                            | yes                                                                        |
| F8  | Named-only (§3.5): every input keyword-only, positional withdrawn or kept as sugar where?                             | open; Meng's musing, 2026-11-30                                            |

---

## 7. Interactions the build must answer

Each of these is a question, not a finding: `TYPICALLY` (R8, U1–U4); deontic contracts, `WITHIN` deadlines and `HENCE` continuations reading a section input (#1117, #1121); field opening (R5, §11.7; #982's capture by spelling); quantifiers and lambdas (`EVERY … WHOSE` reuses field opening); recursion and mutual recursion within a section; mixfix definitions (§3.2.2 of `CLAUDE.md`); `l4 batch`, `jl4-service` and the export schema (R10's `x-l4-tier`, `world` object); `l4 prove` and its refusal of imported section inputs (3176ee244); the norm log; the six non-Haskell backends; `prettyLayout` and the round-trip property (`CLAUDE.md` §3.2); NLG and the document renderer ("a section GIVEN's inputs are what the document takes as given", 296a3e2f1); the LSP; Scalpel's carve of `unstable` onto `main`, positions 54 and 54.5 (GM, 2026-11-30, unchecked here).

---

## 8. Acceptance bar

Accepted by Meng on 2026-11-30 (§1).
As a test, on the branch that builds this:

1. `L4.Discharge`'s post-check pass and the three evaluator workarounds of §4 are deleted, not bypassed.
2. Every open issue in §2's table (#951, #982, #1119, #1120, #1121) has a fixture under the right glob that gives the answer the issue says it should, and the closed ones (#956, #960, #1000, #1115, #1118) keep theirs.
3. **Parity.** For each section-`GIVEN` fixture under `ok/` and each of the five `legal/` files, a hand-threaded twin (every section input written as an ordinary `GIVEN`, every call supplied with `WITH`) gives the same `Result:` blocks, under the snapshot discipline of `CLAUDE.md` §3.2.1 (both runs asserted to have happened).
4. `etc/verify-branch.sh` green.

If 1–3 cannot all hold, the proposal fails and section `GIVEN` is deprecated, which reopens R0's term half (`ASSUME` has no other replacement for its term role).

---

## 9. Not decided

The forks of §6; the marker syntax F2 would need; whether layer 1 lands before layer 2 (it can, §3.3); migration of the 100 + 22 + 1 files of §2, most of which are tests of the current mechanism; the owning sessions of the work in flight that a rewrite of discharge would touch (GM's list, unchecked: L4-Core #881, the TYPICALLY wave, Scalpel's carve, `l4 prove`).

---

## 10. Red team, 2026-11-30

Not yet run.
