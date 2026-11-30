# Red team `sem`: language semantics and the type checker

Reviewed 2026-11-30 against the worktree `/Volumes/transcend/src/l4wt/section-given-factoring` at `5854b575c`.
"Today" means the snapshot binary `redteam/l4-snapshot`, `JL4_LIBRARY_PATH` unset.
Probe files are `redteam/sem/pNN.l4`; every "today" answer below was produced by `l4-snapshot run` on the named probe.
Every "under the proposal" answer is my reading of the quoted rule; the proposal is not built.

## 1. Verdict

**WEAKENS.**
Putting the section input into the checked type is implementable and does remove the two-arity cause, but "factoring is the whole meaning" plus "fill by name" is not well defined as written: it re-proposes subtree scoping against a live witness, it silently changes answers for programs that check today, and three of its "nothing changes" claims (the twin means the same, the elaborated call is an ordinary call, the read-set retires) are false in this checker.

Why WEAKENS and not KILLS: the two findings marked "fatal as written" (sem-1, sem-2) each have a repair that keeps the core idea (the input is in the checked type, the evaluator stops guessing).
What the repairs cost is the proposal's simplicity claims, and the §8 bar as worded.

**Against the §8 bar, as written, the proposal fails; an amended bar is passable.**

- Item 1 ("`L4.Discharge`'s post-check pass ... deleted, not bypassed"): the REWRITE (trailing parameters appended after checking) can be deleted. The read-set fixpoint cannot, unless F4 is "demanded" and sem-2 is answered by migration: it is still needed for the export schema, for `unread-implicit-supply`, and for any reader outside the subtree (sem-2, sem-4, sem-10). If "the pass" means the rewrite, item 1 is passable; if it means the module, it is not.
- Item 2: #951 is not a section-`GIVEN` defect in this tree and #1120 asks for the refusal to stay (§3 below); neither can be shown "fixed" by a fixture.
- Item 3 (hand-threaded parity) cannot hold as written for: `ok/section-given-tdnr.l4` (twin is `check/duplicate-name`, p21); the three fixtures whose goldens pin an unsupplied root as an assumed term (sem-8; a twin with a missing argument does not check); `legal/british-citizen-act.l4` and `legal/promissory-note.l4` (readers outside the declaring subtree, sem-2); and any fixture where an own record input's field shares a section input's name (p14: the twin answers differently).
- An amended bar that is passable: the evaluator workarounds and the post-check rewrite are deleted; the read-set survives as an analysis that changes no type; parity is defined against a twin written with keyword-only inputs at the section-input rank, and the fixtures above are each listed with the ruling that changes or keeps them.

## 2. Findings, most severe first

### sem-1 (fatal as written; repairable) — By-name filling merges two different section inputs, silently, under BOTH branches of F1

The claim attacked: §2 "resolve by `Unique`, never by spelling" and §3.1 "two sibling sections that declare the same name declare two inputs (R3, unchanged)".
The rule that breaks it: §3.2 "each keyword-only input the use does not supply is filled, at check time, from a name in scope at the use with the same name and the same type", and F1's conservative branch "only a section input of the caller".

Witness `sem/p19.l4` (nested, child shadows ancestor):

```l4
§ `A`
    GIVEN x IS A NUMBER TYPICALLY 1
GIVETH A NUMBER
a MEANS x TIMES 10
§§ `B`
    GIVEN x IS A NUMBER TYPICALLY 2
GIVETH A NUMBER
b MEANS x PLUS a
#EVAL b
```

Today: `12` (each input keeps its own default).
Under the proposal, my reading: `b`'s use of `a` must fill `a`'s input `x`; a section input of the caller named `x` of type NUMBER is in scope (`B.x`); so `a WITH x IS x` is written with `B.x`, and the answer is `22`.
Witness `sem/p19b.l4` (the same with `B` a sibling): today a loud `check/ambiguous-root-binders` error that explains the two inputs and offers the bridge; under the proposal, by the same reading, `22` with no diagnostic.
F1's conservative branch reads: "only a section input of the caller, or a `WITH`. Under layer 1 a section input of the caller is simply one of the caller's own inputs, so a same-section call fills; a call from a rule in another section whose own `GIVEN` happens to share the name does not."
The intended reading is probably "same section, same input"; the literal reading admits `B.x`, because `B.x` IS a section input of the caller and the rule matches on name and type.
The text excludes only the caller's OWN `GIVEN`, not the caller's section's.
So R2-as-ruled does not save it unless the match is on the binder, not the spelling.
This is #956/#960 (two binders, one spelling) rebuilt inside the new mechanism.
Silent.
Cheapest repair: a factored parameter carries the identity of the section-heading binder it was copied from (its source range identifies it, as `sectionBinderFor` already relies on, `TypeCheck.hs:6258-6291`), and the automatic fill fires only when the source is the caller's parameter with the SAME identity.
Any other source is written with `WITH`.
That is Lean's `variable` and Coq's `Section` behaviour, and it needs no scope lookup at all.

### sem-2 (fatal as written; repairable only by giving up "no upward inference" or by migrating) — Factoring is `§`-subtree scoping, rejected alternative 2, and its witness is still in the tree

§3.1: "A `GIVEN` under a section heading is shorthand for writing that `GIVEN` on every value definition in the section and its subsections. That is the whole meaning."
§3.2: "the only ways a rule gains an input are its own `GIVEN` and its section's `GIVEN`."
`PROPS-REDTEAM-2026-09-03.md` §5 item 2 rejected subtree scoping because statutes and the corpus put interpretation sections as siblings.
Its witnesses are live at `5854b575c`:

- `jl4/examples/legal/british-citizen-act.l4:3-9` declares six section inputs under `§§ Assumptions`; they are read at `:117-121` under the sibling `§§ Expanded version` (heading at `:103`).
- `jl4/examples/legal/promissory-note.l4:226` declares `NaN` under `§§ Type Definitions`; it is read at `:300` under `§§ Useful Functions` (heading at `:277`).

Both are among the five `legal/` files of the §8.3 parity set.
The proposal does not say what a read from outside the subtree means.
Reading A, the name is not visible there: both files stop checking (loud).
Reading B, the name stays module-visible and the reader takes it: that is a rule gaining an input because its body reads a name, which is the read-set of `Discharge.hs:113-117` under another name, and §3.2's "retires the read-set" is false.
The same hole has a transitive half, measured: `sem/p17.l4` `usesK` (section `T`) calls `k` (section `S`, reads `limit`, no default); today `#EVAL usesK WITH limit IS 2` gives `4`; under §3.2 `usesK` has no `limit`, so the use of `k` is a check error and the `WITH` names nothing.
`sem/p1.l4` is the defaulted variant: today `` `the mid reader` WITH dl IS 9 `` gives `100`; under the proposal `the mid reader` never takes `dl`, the inner use freezes `TYPICALLY 5`, and the root cannot override it.
At a `WITH` that is loud; at an export it is a schema that silently no longer lists `dl` (the read-set subtraction comment at `Discharge.hs:119-124` is about exactly this schema).
Loud at a `WITH` and at an out-of-subtree read; silent at the schema.
Repair: either rule that the corpus hoists such inputs to the common ancestor heading (then sem-4 bites every rule in the file), or keep module-wide visibility and say honestly that a reader outside the subtree acquires the input, which keeps a read-set.

### sem-3 (serious, silent) — "Means exactly what this means" is false: the hand-written twin answers differently

§3.1 says the factored form "means exactly what" the hand-written form means, and §8.3 makes the hand-threaded twin the acceptance test.
Field opening ranks a rule's own inputs and their fields (rungs 2-3) above section inputs (rungs 4-5), `doc/reference/syntax/field-opening.md:138-150`.
Literal factoring moves a section input from rung 4 to rung 2.

- `sem/p14.l4`: section `GIVEN rate IS A NUMBER`, rule `GIVEN p IS A Person` (which has a field `rate`), body `rate`. Today `50` (the opened field wins, silently, as documented at `field-opening.md:154-156`). The twin `sem/p14b.l4` (`GIVEN p IS A Person, rate IS A NUMBER`) gives `3`.
- `sem/p15.l4` and `sem/p15b.l4`: a section record input `firm` and a rule record input `p` sharing a field `name`; today the bare `name` reads `p`'s (supplying `firm` is refused as `check/unread-implicit-supply`, so the body does not read it); the twin is `check/opened-field-collision-at-opening`.
- `sem/p21.l4`: the twin of `jl4/examples/ok/section-given-tdnr.l4:10-13` (three section inputs all named `foo`) is `check/duplicate-name`. That fixture is in the §8.3 set, so parity cannot hold for it as the bar is written.
- `sem/p27.l4`: a directly written read, `other rate MEANS rate WHERE rate MEANS 100` with an own `GIVEN rate IS A NUMBER`, is `check/ambiguous-identifier` today (the local and the own input are both offered). So `sem/p10.l4`'s `other MEANS base PLUS rate WHERE rate MEANS 100` (today `130`, the local read against a SECTION input) becomes that error under literal factoring. (`field-opening.md:141-143` ranks a local above an own input; p27 shows that for two same-typed names the checker reports an ambiguity instead.)
- A rule whose name equals an ancestor's section input (#982's variant (b)) becomes `check/duplicate-name` ("the defined term and all its inputs must have distinct names", seen in p21).

The first is silent; the rest are loud.
Repair: say that a factored input is NOT an own input for ranking: it keeps rungs 4-5, may repeat a name at another type, and may share a name with a local.
Then factoring is not a pre-check textual desugaring; it is a checker notion, and §8.3's twin has to be defined per fixture, not assumed to exist.

### sem-4 (serious) — F4 is not a detail: "demanded" breaks working cross-section programs, and every other answer keeps the read-set

§3.1 says an unread input "inside the module ... is invisible, because layer 2 fills it".
That holds only for callers under the same heading.
`sem/p17.l4`: `c MEANS 5` sits in section `S` (input `limit`, no default) and never reads it; `usesC MEANS c PLUS 1` sits in section `T`; today `#EVAL usesC` is `6`.
`sem/p3.l4`: `` `double threshold` `` in another section gives `36` today, and `#EVAL threshold` inside the section gives `18`.
Under §3.2 ("If there is none ... the use is a check error") each of these uses is an error, for an input nobody reads.
The same holds for every importer of any rule in such a section.
"Optional when unread" or "dropped" needs to know which rules read which inputs, transitively and across mutual recursion, before or while types are assigned: that is `readSets` (`Discharge.hs:139`), now needed at check time, where the callee's body may not have been checked yet.
So §3.2's "this also retires the read-set" and §4's deletion of the pass cannot both stand with any F4 answer except "demanded".
Loud (a check error on a program that works today).
A second cost of factoring every rule: a constant that reads nothing stops being a shared 0-ary thunk and becomes a function evaluated at each use (the sharing argument is `Discharge.hs:290-296`); unmeasured, silent, performance only.

### sem-5 (serious, loud at build time) — "Keyword-only" does not exist in the type, and the "ordinary named call" has no AST or surface form in three positions

A function type is `Fun Anno [OptionallyNamedType n] (Type' n)` and a parameter is `MkOptionallyNamedType Anno (Maybe n) (Type' n)` (`Syntax.hs:156`, `:182-183`): there is no keyword-only marker.
`sem/p23.l4`: with the input written as an ordinary `GIVEN`, `f 2 4` gives `8` and `adder 5` (own `GIVEN rate`) type-checks and prints `<function>`, binding `rate` to `5`.
So #1119 is not fixed "by construction": it needs a new distinction in `Fun` that unification, hover, the export schema, serialised interfaces and 82 `MkOptionallyNamedType` sites in 27 files must respect (`grep -rn MkOptionallyNamedType --include=*.hs`).
§3.2 says the fill is written as "the ordinary call `` `is disqualified` WITH issuer IS issuer ``" and "nothing about evaluation changes".
Three positions have no such form:

1. A positional call. `App Anno n [Expr n]` has no named slot (`Syntax.hs:316`), and the mixed spelling is a parse error (`sem/p25.l4`: `#EVAL f 2 WITH rate IS 4` gives `parse/unexpected-WITH`; R1, `IMPLICIT-PROPS-DESIGN.md:970-977`). The elaborator must rewrite every positional call to all-named, or append trailing positionals as `Discharge.hs:340` does today; the second prints as `` `the reader` OF dl `` (#1121) and does not re-check under "never given by position".
2. A rule with positional inputs used as a value (`all adult ps`, `sem/p16.l4`, works today). `f WITH limit IS limit` alone is `check/missing-named-arguments` today (`sem/p24.l4`), so the fill must be the eta-expansion of `Discharge.hs:385-391`, which mints `Unique`s; that machinery moves into the checker, it is not deleted.
3. A returned function applied directly (#1119, `` `adder` 5 ``). The head of an application is a name, and `(adder 3) 5` is `parse/unexpected-number` (`sem/p26.l4`); `adder 3 5` is `check/wrong-argument-count` (`sem/p18.l4`). There is no core form for "fill, then apply the result". It needs a new node or a minted `WHERE` local.

The printer problem is solvable by the existing precedent: a `TYPICALLY` fill is marked `DefaultFill` and `Print.hs:1048-1061` drops it; a scope fill needs the same mark, in `App` and `Var` positions that have no place to carry one today.
Note the design reason recorded against doing this at all: `EvaluateLazy.hs:1130-1134` says discharge is kept out of the checker so that "the module the LSP hovers over, the printers re-emit and the backends lower [is] exactly the module the author wrote".

### sem-6 (serious, silent) — F1 reopened plus F7 changes the answers of programs that check clean today

All in `sem/p10.l4`, `sem/p12.l4`, `sem/p20.l4`; all exit 0 today.

- `outside rate MEANS base` in another section with its own `GIVEN rate`, `#EVAL outside 50`: today `30`; reopened, `500`.
- `map (GIVEN rate YIELD base PLUS rate) (LIST 1, 2)`: today `LIST 31, 32`; reopened, the lambda binder fills `base`, `LIST 11, 22`.
- p12: section `GIVEN age IS A NUMBER TYPICALLY 99`, reader `` `is adult` ``, called from a rule with `GIVEN applicant IS A Person` whose field `age` is opened: today `TRUE`; with "a field opened from a record input" as a source and F7 = yes, `applicant's age` (5) fills, `FALSE`.
- p20: `all (GIVEN applicant YIELD `is adult`) household` with the section's `applicant` supplied at the root: today `TRUE` (the root's 40-year-old; the binder is ignored); reopened, `FALSE` (the 5-year-old). Here the reopened answer is the one the author plainly meant, and today's is the surprise. This is the strongest single case FOR reopening.

Opened fields as sources also re-create #982's mechanism: the fill has no written token, so the checker must synthesise `applicant's age` and resolve `applicant` itself, and the ranking that today lives only in `Desugar.openFields` (pre-check, by spelling, `Desugar.hs:645-780`) must be duplicated in the checker.
Repair: opened fields are never sources; lambda and quantifier binders are sources only under a ruling that names them.

### sem-7 (serious) — Name-and-type matching (F3) is not well defined where a source's type is still an inference variable

L4 allows untyped binders: a lambda (`GIVEN rate YIELD …`, p10), an untyped section `GIVEN` (`sem/p6.l4` checks and runs), a `WHERE` local without a signature.
`inferLamGivens` gives them fresh variables (`TypeCheck.hs:5651-5652`).
"Same name and same type, else fall through to a farther name or the default" must then decide equality against an unsolved variable.
If it unifies, a name coincidence drives type inference and a valid program can be rejected; if it waits, the checker needs deferred constraints it does not have; if it decides on what is known so far, the answer depends on whether `base` or the other operand is checked first.
Silent if the checker unifies or decides early (a different source is chosen with no diagnostic); loud if it rejects.
Repair: match by name (or by identity, sem-1) and make a type mismatch an error at the use, never a fall-through; and refuse untyped section `GIVEN`s as sinks.
Signature order itself is not a problem: a rule's inputs are known from the signature scan before any body is checked, so recursion and mutual recursion (`sem/p13.l4`: `fact`, `even`/`odd`, a mixfix `scaled by`) are well defined under factoring with identity matching.

### sem-8 (serious) — The root is unspecified, and "assumed term" disappears without being ruled

§3.1: directives "are uses, not definitions"; §3.2: an unfilled use with no default "is a check error".
Today an unsupplied input at a root is an assumed term, and evaluation proceeds until it is needed: `sem/p3.l4` `#EVAL lazy` (`TRUE OR applicant's bankrupt`) gives `TRUE` with nothing supplied, and `#EVAL solvent` reports the assumed term.
Three `ok/` goldens pin that text for an unsupplied section input at a root, each read: `jl4/examples/ok/tests/section-given-discharge.golden:18-21` (for `section-given-discharge.l4:52`, `#EVAL doubled`, under the comment "Nothing supplied: still an assumed term"), `section-given-import-operand-unset.golden:4-14` (for `:17-19` of its source, an imported reader "WITH NO DEFAULT"), and `section-given-import-contract-unset.golden:4-14`.
Loud (check errors where there were results).
#1119's own expected behaviour says "With no `TYPICALLY` default, both should stop on the assumed term".
Under the proposal these are check errors, their twins have no `Result:` block to compare, and the residual printing of a contract with an unsupplied deadline (`WITHIN bobdl` in #1121) has no value to print.
§8 says deprecation "reopens R0's term half"; so does building the proposal, because §4 deletes the 0-ary placeholder that is the assumed term.
Repair: rule what a directive inside a section sees; the cheapest consistent answer is that a root with no supply fills an explicit "not supplied" value that is stuck when forced, which keeps today's answers and needs no placeholder declaration.

### sem-9 (serious, loud) — Computed fields read section inputs today; the proposal excludes `DECLARE`

`sem/p4.l4`: `adult IS A BOOLEAN MEANS age AT LEAST limit` under a section with `GIVEN limit … TYPICALLY 18`; today `(Person WITH age IS 20)'s adult` is `TRUE` and `ok WITH limit IS 21` is `FALSE`.
Discharge handles it at `Discharge.hs:351-353` (the `Proj` case).
`field-opening.md:188-191` says a section `GIVEN` "puts nothing in scope inside a computed field"; that sentence is on the field-opening page and may be about opened fields only, so I do not call the probe a contradiction of it; the probe shows that a read of the section input BY NAME inside a computed field runs today.
§3.1 says factoring does not reach `DECLARE`; a projection `p's adult` has no place to write a fill.
Repair: rule it one way; if kept, `Proj` on a computed field is a fill site and elaborates to an application, as today.

### sem-10 (minor) — §4's deletion list is incomplete

- `dischargedImportClosure` has a third call site at `Machine.hs:8439` (the comment above it cites #1115); `autoApplyDischargedImport` is called at `Machine.hs:2970`, `2978`, `3331`, `3334`, `9741`.
- `jl4/app/L4/Cli/Batch.hs:99` imports `readSets` and `sectionBinders` (it refuses a `WITH` for an input the export does not read, `:337`); `jl4-service/src/Backend/Jl4.hs:48` imports `sectionBinders` for per-request root fills (`:549`); `jl4-core/src/L4/Export.hs:740-754` uses the import refusal.
- Five post-check errors are computed by the pass and go with it: `UnreadImplicitSupply`, `AmbiguousImplicitSupply`, `MisdeliveredImplicitSupply`, `AmbiguousRootBinders`, and the export refusal (`TypeCheck.hs:331-369`). Under factoring `unread-implicit-supply` can no longer fire for any rule under the heading (the error as it fires today: `sem/p15.l4`), so a `WITH` that does nothing becomes legal and silent unless a read-set survives to detect it.
- The presumption switch (`dischargeModuleWith presume`, `Discharge.hs:246-252`, `EvaluateLazy.hs:1136-1138`) decides at evaluation time whether a section default is filled; a default written into the call at check time must carry the `DefaultFill` mark and be honoured there instead.

None blocks the design; all are work the proposal does not count.

### sem-11 (minor) — Shapes the proposal does not mention

- `ASSUME` declarations inside a section: §3.1 lists rules, constants and contract-valued rules; say that an `ASSUME` takes no factored input.
- A `TYPICALLY` that reads another input: not reachable today, because a default must be a literal (`sem/p9.l4`: `check/typically-value-not-a-literal`). If that is ever lifted, a default copied into each call site is resolved in the wrong scope and loses "forced once" (`Discharge.hs:290-296`). Keep the literal rule or resolve defaults at the declaration.
- A section-level type variable is not polymorphic today (`sem/p11.l4`: `GIVEN a IS A TYPE, xs IS A LIST OF a` then `WITH xs IS LIST 1, 2` is a type mismatch against a rigid `a`). Factoring would make it mean what Lean's `variable {α}` means. That is a gain, and a change, and should be ruled.
- Explicit partial supply as a value, `addl WITH limit IS 5` passed to a higher-order rule, is `check/missing-named-arguments` today (p24); under F6 it is the natural explicit form of what filling does implicitly and should be allowed.

## 3. The open issues

| issue                       | verdict                                                                                            | why                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| --------------------------- | -------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| #951                        | **left**                                                                                           | At `5854b575c` the value is an `ASSUME`, not a section `GIVEN`: `jl4/examples/canon/us/regcf/regcf.l4:494` (`grep -n "COVID-19 temporary rules, Rule 201"`; `grep -n "^    GIVEN"` on that file returns nothing). I did not re-run the issue's `l4 batch` repro. The proposal does not touch `ASSUME`. §2's table lists it under the cause the proposal removes; for the current tree that is wrong. If it were a section input with no default, the importer's use would be a check error (§3.2), which makes validate and run agree only by rejecting the file. |
| #982 (a), `WHERE` local     | **changes from silent to loud, by accident of literal factoring**                                  | The twin is `check/ambiguous-identifier` today (`sem/p22.l4`). If sem-3's repair is taken (factored inputs keep their own rung), it is left, and needs `projectOn` (`Desugar.hs:775-780`) to emit a resolved reference.                                                                                                                                                                                                                                                                                                                                           |
| #982 (b), nearer definition | **changes to loud** under literal factoring (`check/duplicate-name`), or left under sem-3's repair | same reason                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| #1119                       | **needs extra work**                                                                               | The input is in the type, so the importer and the one-file answers can agree; but `` `adder` 5 `` needs a keyword-only marker in `Fun` and a core form for applying a filled result (sem-5, points 1 and 3). Its "no default: stop on the assumed term" half contradicts §3.2 (sem-8).                                                                                                                                                                                                                                                                            |
| #1120                       | **made moot, not fixed; needs the same extra work as #1119**                                       | The issue says "The refusal stays" and asks only for better wording. Under the proposal the input is a named parameter of the imported rule, so `WITH rate IS 4` is an ordinary named argument and the documented refusal (`section-given.md:445-456`) is reversed. That depends on the keyword-only marker of sem-5, so that `` `the window` `` at type NUMBER and `` `the window` WITH rate IS 4 `` both check.                                                                                                                                                 |
| #1121                       | **needs extra work, and changes the answer**                                                       | One spelling in both files is achievable only if fills are marked and the printer drops them (sem-5). The semantics change: `the mid reader` no longer carries `dl` (sem-2), so the continuation is `` `the reader` `` with `dl` frozen at its default.                                                                                                                                                                                                                                                                                                           |

## 4. Forks

| fork | recommendation                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | the one reason                                                                                                                                                                          |
| ---- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| F1   | Neither as worded. Automatic fill only from the caller's parameter that is the SAME heading binder (identity); everything else by `WITH`. Reopen for quantifier and lambda binders only as a separate, named ruling.                                                                                                                                                                                                                                                                                                                                                                                                              | p19: "a section input of the caller with that name" already merges two inputs silently (sem-1).                                                                                         |
| F2   | Section inputs only, and build the keyword-only marker in `Fun` first.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | Without the marker `f 2 4` binds the input by position today (p23), so layer 1 alone cannot be built.                                                                                   |
| F3   | By identity or name; a type mismatch is an error, not a fall-through.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | A fall-through on type is undefined against an unsolved inference variable (sem-7).                                                                                                     |
| F4   | Not "demanded". Optional when unread, with the read-set kept as a post-check fact for the schema and for diagnostics, and said so.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | p17 and p3: "demanded" rejects working cross-section uses of rules that read nothing (sem-4).                                                                                           |
| F5   | Keep the error (R2).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              | The twin of a restatement is `check/duplicate-name` or `ambiguous-identifier` today (p21, p22); "same input" needs a new merge rule, and sem-1 shows merging by spelling is the hazard. |
| F6   | Yes, at the use, for keyword-only inputs; and rule the three elaborations of sem-5 with it.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | A value use that is not filled is today's `<function>` bug (#1119).                                                                                                                     |
| F7   | Under identity matching the question disappears (a same-binder flow is not a coincidence). Under by-name matching: no.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | p12: an opened field named like the input overrides a declared default with no token written (sem-6).                                                                                   |
| F8   | Out of scope until F1-F7 are settled. On call versus value under named-only: "a use fills what it can and is a value of what is left" makes the TYPE of a bare reference depend on which names happen to be in scope at that use, so the same reference is a BOOLEAN in one rule and a function in the next, and every sem-6 coincidence changes a type, not only a value; "a use is a call, a value needs an explicit form" is the only reading under which a use has one type, and it needs that explicit form invented, because the language has no application of an expression (p26) and no partial named application (p24). | The type of a use must not depend on its scope.                                                                                                                                         |

## 5. What I tried that the proposal survived

- **Inference order for filling.** Filling needs the callee's input names and declared types, not its inferred result type; the signature scan supplies them before any body is checked (`sectionBinderFor`'s own argument, `TypeCheck.hs:6244-6253`). Typed section inputs are safe.
- **Recursion and mutual recursion in a section** (`sem/p13.l4`: `fact 3` = 18, `odd` via `even`, today). Each member has the input by position in the file, and a recursive call fills from the caller's own copy. No fixpoint is needed for typing. Survives, given identity matching.
- **Mixfix definitions** (``2 `scaled by` 3`` in p13, today 12 with `rate` 2). A mixfix use is a positional call, so it shares sem-5 point 1 and nothing worse.
- **Contract-valued rules.** In #1121's program `HENCE `the reader` is a bare reference in a continuation, and the issue's one-file output shows discharge already rewrites it as a call there (` (`the reader` OF dl) ``), so the position is an ordinary use. I did not read `checkDeonton` and did not run a contract probe; this is an argument from the issue's output, not a measurement. The damage I can show is sem-2's (the outer rule no longer carries the inner input).
- **Laziness.** Argued from the proposal's text, not probed: §3.2 writes the fill into the call as an argument expression resolved at check time, so there is no run-time lookup whose answer could depend on when a thunk is forced. I looked for a counter-case through lambdas and returned functions (p10, p16) and found only the static hazards of sem-6.
- **Records built with `WITH`, and `WHERE`-local definitions** (`sem/p28.l4`, today: `dflt MEANS Person WITH age IS limit` gives `Person OF 7` under `WITH limit IS 7`; a `WHERE`-local `helper n MEANS n PLUS limit` gives `9`). A constructor is not a rule and takes no factored input; a local closes over its rule's parameter lexically. Neither needs anything from the proposal. Survives.
- **Typos.** With no upward inference a misspelt name is still an error at the definition; rejected alternative 6's witness is met.
- **Not examined:** `EVERY … WHOSE` (my probe of it did not parse, and I did not pursue the syntax); the quantifier-binder case is covered only through the lambda form (p20). `ASSUME` inside a section and non-literal `TYPICALLY` are at sem-11.
- **Import.** With the input in the type, an importer sees one arity; I found no case that needs `dischargedImportClosure` once sem-5's marker and forms exist. R-X3's end state does hold by construction for readers under the heading.
