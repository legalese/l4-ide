# Pattern names refer when they can — retiring `EXACTLY`

**Status on `main`, 2026-12-20: written for `unstable`, and brought to `main` with the change that carries R1, R2, R3, R5, R7 and §6 there.
That change was built on 2026-12-12 and revised to 2026-12-14, with `main`'s #1014 and #1023 merged in; at that merge it passed `jl4-test`, `jl4-core-test`, `jl4-lsp-test`, `jl4-mlir-test`, `jl4-service-test`, `l4-cli-test`, `l4-agreement-test` and `doc/test-docs.sh`.
It was revised again on 2026-12-15, after that merge, and `etc/verify-branch.sh` (which runs `jl4-test`, `jl4-core-test`, `jl4-service-test`, `l4-cli-test` and `doc/test-docs.sh`), `jl4-mlir-test`, `jl4-lsp-test` and `l4-agreement-test` then passed, apart from two `jl4-test` slices that select no examples on a branch based on `main` and six steps that need `etc/*.mjs` scripts that `main` does not have.
The checker's reading of a rule's action changed once more on 2026-12-18: the type a rule is declared to have now reaches the head of its action before the arguments are read ("Limits of this change", the bullet on a parameterised action type), and the verification claims above are for the revision they name, not for that change.
On 2026-12-20 `main` (632d1af83) was merged in, and at the commit "check: the comment on the notice's wording says what the wording is, and where it is written", `etc/verify-branch.sh --base 632d1af83` passed the build, `jl4-test` (2,113 examples over its slices), `l4-cli-test` (771, 7 pending), `jl4-core-test` (1,103), `jl4-service-test` (615), `doc/test-docs.sh`, prettier and the commit trailers, and `jl4-lsp-test` (227), `jl4-mlir-test` and `l4-agreement-test` (418) passed run apart from it.
The steps of that run that failed are the two `jl4-test` slices that select no examples on a branch based on `main`, and eight steps that need `etc/*.mjs` scripts that `main` does not have: the three conditional probes, `check-corpus-goldens`, `check-canon-citations` and its self-test, and `sync-canon` and its self-test.
On 2026-12-20 `main` was merged in again, at 9dba63f2fb, which brings the export check of #783, and at that merge (one conflict, the import lines of `jl4-mlir/test/Main.hs`, resolved by keeping both) `etc/verify-branch.sh --base 9dba63f2fb` passed the build, `jl4-test` (2,119 examples over its slices), `l4-cli-test` (772, 55 pending), `jl4-core-test` (1,180), `jl4-service-test` (622), `doc/test-docs.sh`, prettier and the commit trailers, and `jl4-lsp-test` (228), `jl4-mlir-test` and `l4-agreement-test` (418) passed run apart from it, with the same failing steps.
On 2026-12-20 `main` was merged in a third time, at 48f25ea807, which brings #1144, #1145, #986 and #1141 (the merge conflicted in the export list of `jl4-service/src/Backend/Jl4.hs`, in `updateMixfix` and the old matching of mixfix calls in `jl4-core/src/L4/TypeCheck.hs`, and in a parse error of `jl4-core/test/NestedParenParserSpec.hs`, resolved as its message says), three commits follow it, on how a bracket in an action argument is read after #1141 and on the warning `EXACTLY` draws, and at the last of them, "specs: say how a bracket in an action argument is read, and what it does not read", `etc/verify-branch.sh --base 48f25ea807` passed the build, `jl4-test` (2,232 examples over its slices), `l4-cli-test` (816, 7 pending), `jl4-core-test` (1,223), `jl4-service-test` (635), `doc/test-docs.sh`, prettier and the commit trailers, and `jl4-lsp-test` (279), `jl4-mlir-test` (70) and `l4-agreement-test` (418) passed run apart from it, with the same failing steps.
It is proposed, not merged: until it merges, `main` has none of what the next section lists.
Everything under the heading "Status on `unstable`" is `unstable`'s text, as it stood on 2026-12-12, when this copy was made, except as listed here.**

### What `main` has once this change is in

- **R1**, at the head of an action and in every argument (`checkActionPattern` and `actionNameReading`, `jl4-core/src/L4/TypeCheck.hs`). On `unstable` the head's half of the rule arrived in an earlier commit than this spec describes (§3); on `main` it arrives with this change, because one helper reads both positions.
  A bracket in an argument that R1 reads as an expression is read as the type checker reads the same text anywhere else in an expression (`patternAsExpr` and `phraseOutcome`, `jl4-core/src/L4/TypeCheck.hs`).
  A name applied with `OF`, `(bump OF price)`, is the application it says, as the expression parser makes it.
  A name followed by items without `OF` is a phrase, so a call of a mixfix rule in scope, ``(price `plus` 50)``, ``(n `doubled`)`` or `(price plus 50)`, is read as the call, whether the head is an input, a rule or any other name that R1 reads as a reference.
  With no word of a rule in the bracket, the head is applied to the items after it when the head is a function, and an item that is not a function followed by one that is reads as an infix name, as in an expression (`2 pow 3`, and `(n bump)` for an input `n`).
  A head that R1 reads as a constructor makes a constructor pattern, with a word of a rule in the bracket or without one; "Limits of this change" says what is refused.
  Decided by Claude 2026-12-20, pending Meng's review: a bracket that reads two ways, such as ``(price `plus` 50 `plus` 1)`` with one rule `_ plus _`, is refused as `check/ambiguous-phrase`, as it is in an expression, and is not read as a name applied to the rest.
- **R2**: a bracketed group in pattern position is read as a pattern, and as an expression where it cannot be one (`parenPatternOrExpr`, `jl4-core/src/L4/Parser.hs`). Pattern groups join the parser's group memo, as A.7 describes.
- **R3**: `EXACTLY` is deprecated, not removed: the warning is `lint/deprecated-exactly`, and the editor tags it Deprecated. The form that says to drop the keyword, and that nothing is broken, is given only when the action's pattern checks, each argument and `FOLLOWED BY` element included, and the action type it is checked against: an error anywhere in that pattern withholds it for every `EXACTLY` in it, and an error in the action's `PROVIDED`, `WITHIN`, `HENCE` or `LEST` does not. Decided by Claude 2026-12-14, pending Meng's review: an error anywhere in an action's pattern withholds the "nothing is broken" warning for every `EXACTLY` in it, not only for the one beside the error. The two forms that say the keyword cannot be dropped are given whatever the check of the operand says: beside its error when it names nothing in scope or names a constructor and a value of the same type, and alone when the constructor and the value differ in type and the value fits.
  A third form says the keyword cannot be dropped for a bracket that, without the keyword, is read as a pattern that the rule does not mean.
  In one kind, a name that R1 does not read as a reference stands where the bracket is read as a pattern for it: a constructor with a word of a rule after it, a name that is a constructor and a value, a field selector, or a name that names nothing in scope.
  The name is the first name of the bracket, or it stands in the arguments of the constructors that lead from the start, at any depth, or in an element of a `FOLLOWED BY`.
  In the other kind, a bracket starts with a name that refers to something and has an argument that holds a `FOLLOWED BY`, whether the name is applied to it or starts a call of a rule with words of its own, which `patternAsExpr` cannot make an expression of (`PatCons` has none), so the rule is refused.
  That kind is a limit of this change, and its choice is labelled under "Limits of this change".
  Without the keyword such a bracket is usually read as a pattern, and then the rule is refused or means something else.
  The warning keeps the keyword needlessly in two cases, where deleting only the keyword would work: a bracket whose items the pattern parser cannot read, such as one with a genitive in it, which is read as an expression, and a name at the start of a phrase that is itself in brackets, because the advised text prints the name without them.
  The form is given whatever the check of the operand says, as the other two are.
  A constructor applied to arguments that are read as they are in the expression, `EXACTLY (Box 3)` or `EXACTLY (Box (bump price))`, and a `FOLLOWED BY` of such elements, `EXACTLY (price FOLLOWED BY ns)` where `ns` is an input, are advised as before.
  The third form says what to write instead (changed 2026-12-22, after review): for a field, the genitive, `(order's total)` for `(total order)`, which needs no keyword; otherwise a name for the value in a `WHERE`.
  Decided by Claude 2026-12-20, pending Meng's review: it does not advise the `OF` form, which needs the checked name of the rule, and the warning does not have it.
- **R5**: the notice is `lint/action-pattern-reference`, severity Information, in the wording of §10, item 2, with the definition's place written as the errors of R7 write it, `(defined at lease.l4:4:1-19)` (file, line, column), where §10 shows `(defined at line 18)`. Decided by Claude 2026-12-14, pending Meng's review: the note writes the place as `(defined at file:line:col)`, as this check's other errors do, where the ruled wording shows `(defined at line 18)`. It names the definition the reference resolved to, which for a name with several meanings is the one whose type fits. It is not given beside the refusal of a name whose meanings other than a field are all functions (`check/action-pattern-not-comparable`), which draws that error alone: ruled by Meng 2026-12-19, with the case of a field placeholder spelled like a function ("Limits of this change"), and for that refusal only. Decided by Claude 2026-12-14, pending Meng's review: the notice is withheld only when the reference check itself reports an error, so a name that is ambiguous (`check/ambiguous-identifier`) draws that error alone too, and a name that checks but does not fit its slot still draws the notice beside `check/type-mismatch`.
- **R6**: R1 and R3 are for deontic actions only, as decided: in a `CONSIDER`, a bare name still binds and `EXACTLY` is not deprecated. R2 is not limited to actions, because the parser reads a `WHEN` and an action with the same production. So a bracketed expression now parses in a `WHEN`, as in `WHEN (base PLUS 1)`, which was `parse/unexpected-PLUS` before, and it is compared with the scrutinee as a value, as `EXACTLY` would compare it (run on this change and on `unstable`: with `base` 5, `CONSIDER x WHEN (base PLUS 1)` matches 6 and not 7).
- **R7**: both errors, `check/type-mismatch` with the two corrections and `check/action-pattern-not-comparable`. A function named as an argument draws the second alone, not the first as well, and so does a value whose type holds a function (a `LIST OF` functions) and a name with no signature defined below the rule, or a list or a `MAYBE` made of one, or the argument of a constructor, written where the slot holds a function or a type that holds one (its own type is not fully known when the rule is checked), when the known part of its type fits the slot. A value whose type is known and does not hold a function draws `check/type-mismatch` there, as it can be compared.
- **§6**: the printer writes a pinned name or literal bare, a pinned expression in brackets, and keeps `EXACTLY` where the source wrote it.
- **One evaluator change**, which `unstable` made earlier for `EXACTLY` alone: an expression pinned in the second or a later argument of an action was evaluated in the scope the previous argument had produced and failed at run time with "is not in scope". A bare name that refers to something is the same pinned pattern, so R1 reaches this frame on every later argument (`PatApp1`, `jl4-core/src/L4/EvaluateLazy/Machine.hs`).

### What it does not have

- **R4.** `main` has no `EVERY`, so there is no `QuantifierVariableRebound` to retire.
- **§8**, hover and semantic tokens for which reading was taken: not done by the change this page describes (§10 item 4), and not done by this one either.
- **§10, item 1**, the removal of the keyword: not done. `EXACTLY` stays deprecated, as on `unstable`. The removal waits for this change to be on `main`.
- **The `CONSIDER` guard** `WHEN … PROVIDED …` of §4 R6: not carried. It is a feature of its own.
- **`etc/survey-pattern-binders.py` and `etc/status-board-decisions.json`**: not carried. The survey of this page's Appendix A was re-run on `main` for Appendix M with the script, adapted to the shape of `main`'s syntax tree, and the script itself is not committed.
- **Appendix B**, the build plan of the `unstable` change: not carried.
- **The constructor-overload fixture** `ok/regulative-exactly-constructor-overload.l4` of §4 R3: not carried. On `main` an expression that names both a constructor and a value of one type is reported as ambiguous (`check/ambiguous-identifier`), so that file does not check. The third kind of advice (`KeepItShadowedByConstructor`) is carried as on `unstable`, and on `main` it accompanies the ambiguity error.

### Where `main` differs from `unstable`

Ruled by Meng 2026-12-19: the eight differences below are accepted, and so is leaving out the constructor-overload fixture that "What it does not have" lists, with one change: this change does not bump the plugin's version (item 8), and the bump is made with the first `main` release after it merges.

1. **Lexical or not.** `CheckEnv.localBindings` came to `unstable` with section scoping (`main` has none). This change carries the marking only: `extendKnownMany` records the names it brings into scope, `extendKnownGlobalMany` does not, the module's top-level names come in through the second, and `WHERE` and `LET` names are marked in `withScanTypeAndSigEnvironment`. Nothing but `actionNameReading` reads the set. There are no section-level binders on `main`, so that row of R1's table has no case.
2. **The head** is covered by R1 with the arguments, as above.
3. **The corpus** is `main`'s own, so the numbers in §5 and Appendix A are `unstable`'s, and Appendix M gives `main`'s.
4. **A rule input with the same name as a top-level definition.** `unstable` resolves a rule's own input ahead of a top-level name of the same spelling (`resolveTerm'`). `main` has no such rule, so the two are ambiguous there, in every expression of the rule, and a name in an action now resolves as it does in every other expression on `main`: `MUST pay fee`, with a `GIVEN fee` and a top-level `fee`, is `check/ambiguous-identifier`. On `main` before this change the file checked clean, `fee` in the action was a placeholder, and any payment fulfilled the duty; on `unstable` the input wins and only a payment of that input does. Rename one of the two. The behaviour is not changed here.
5. **A sibling `WHERE` or `LET` name is lexical.** `unstable` does not mark the `WHERE` and `LET` names of a sibling's body, so an action that names a sibling there draws the notice of R5 (a `WHERE` that defines `twice MEANS base TIMES 2` and a sibling `duty MEANS PARTY Ann MUST pay twice WITHIN 5`). Here every `WHERE` and `LET` name is marked lexical, in `withScanTypeAndSigEnvironment`, and the same file draws no notice: a sibling is a local, and the notice is for names that are not.
6. **This copy** differs from `unstable`'s text in these places, besides the sections above. It omits times of day and local paths. It omits the names of two people who wrote the first version of the feature, and in one quotation replaces them with "[the two authors]". In §4 R6's follow-up it drops a role label that stood before the word "Recommendation". In §10 it drops a reference to the process that wrote the page. In §4 R2 and A.6 it replaces the name of a local build with a plain description of it ("a binary built from"). Every other quoted word is unchanged.
7. **Place and section numbers.** The page stays in `specs/todo/` and keeps `unstable`'s section numbers, so that a citation of one of its sections means the same section on both branches.
8. **The plugin is not changed.** The four files that carry its version are `.claude-plugin/marketplace.json`, `.github/plugin/marketplace.json`, `plugins/l4-computational-law/.claude-plugin/plugin.json` and `plugins/l4-computational-law/plugin.json`, and this change leaves each as `main` has it: 0.4.1 at `main`'s merge 48f25ea807, where the change was begun at 0.3.0. It leaves the plugin's skill, `plugins/l4-computational-law/skills/writing-l4-rules/SKILL.md`, as `main` has it too, and that still teaches `EXACTLY` for comparing. A fresh install takes the skill from `main` and the latest released `l4`, and until a release carries this change that `l4` reads a bare input name in an action as a placeholder, so the changed skill would teach ``MUST `pay` price`` to an `l4` for which any payment fulfils it, where the old example, ``MUST `pay` (EXACTLY price)``, reads the same on both. The skill's change, which is the example, the advice to compare with `EXACTLY` and a bullet on what a name in an action means, goes in with the version bump, together with the first `main` release (`main-tag.yml`) after this merges. Installs key on the version, so an installed copy keeps the skill it has until that bump. The held text is in this branch's history, in the commit "docs: the plugin's writing-l4-rules skill says what a name in an action means", which stays there through the merge. The reference pages that this change rewrites, `doc/reference/regulative/PARTY.md` and `consequences.md` among them, are not held: they describe the change from the merge. This repository does not record where the documentation site publishes `doc/` from. A reader who runs a released `l4` from before the first release after this merge still gets a bare name read as a placeholder, so until that release the held skill and these pages disagree. Decided by Claude 2026-12-19, pending Meng's review: the reference pages this change rewrites are not held for the release. The bump is for Meng to approve when it comes. Changed 2026-12-22: the skill no longer waits for the release. At 0.4.2 its example compares with `PROVIDED`, which reads the same before and after this change, and its bullet sends the reader to `consequences.md`.

### Limits of this change

- **A field selector spelled like a function in scope.** A field of a record, written as a placeholder in an argument of an action, is `check/action-pattern-not-comparable` when a function in scope has the same spelling, whether the file defines it or imports it, and however many functions have it. R1's table leaves every field selector out of an argument's meanings (`actionNameReading`), and the reference the checker builds for the name resolves among the rest, so such a name's only meanings are the functions, and no function can be compared. With `IMPORT prelude` and a field `count`, `MUST ship count` (the idiom of A.4) is such a case, and so are the prelude's `sum`, `product` and, with two functions each, `max`, `min`, `maximum` and `minimum` (each checked as a field of an action, 2026-12-13); a function the file defines itself is the same. The error is the only diagnostic given, and for several functions it names each with its type. Which later uses of the refused name draw errors is the next bullet. A field spelled like a value refers to the value, as any name does: a constant of the file or an imported one checks, with the notice of R5, and a value of another type than the slot's is `check/type-mismatch` with the two corrections of R7. A name with a function and a non-function meaning is read as before, and the head of an action is not changed. On 2026-12-12 and 2026-12-13 `unstable` gave `check/ambiguous-identifier` for the same files and drew the notice beside it: for `count`, checked with an `l4` that has #1011, the newest commit of `unstable` on 2026-12-12; for `sum`, `product`, `max`, `min`, `maximum`, `minimum` and a function of the file, run on 2026-12-13 with an `l4` given as built from `unstable`. The `--version` of both says only "dev", so neither commit is recorded here. On 2026-12-19, with `unstable` at 3861ba989, it gave `check/ambiguous-identifier` alone, with no notice, for the same files. On `main` before this change the name was a placeholder and the file checked clean. Ruled by Meng 2026-12-19: in an action argument, a name whose meanings other than a field are all functions is refused (`check/action-pattern-not-comparable`), alone, naming both fixes, whether the function is the file's own, imported from the author's own module or imported from a library, as built at the head that was pushed on 2026-12-15 (the commit "docs: a placeholder in an action is not in scope after LEST"); the name stays the placeholder for the rest of the rule where the type of its field is settled and holds no function (next bullet); `consequences.md`, the errors reference and this page's limits name the case; the corpus is patched wherever the refusal breaks a file; and the same change goes to `unstable` as a pull request of its own. The three choices of the bullet on a parameterised action type came after that head and are not covered by it.
- **Later uses of a name refused as a function.**
  Where the type of the field is settled and holds no function (a number, a text, a date, a list or a `MAYBE` of such a type, or a record, whose fields are not looked into), a use of the refused name later in the same rule, in its `PROVIDED` or after `HENCE`, is a use of the placeholder and draws no error of its own: the checker still binds the name for the rest of the rule, as it does where nothing is refused.
  This holds whatever the function is and whatever else has its spelling: a field of the action, a function of the file, a `WHERE` local, a rule's input that is a function, an imported function, and a name that is no field of any record.
  A later use that leaves open whether the name means the placeholder or the function, an item of a `LIST` or the argument of a function that takes a value of any type, finds both and draws `check/ambiguous-identifier`: `PROVIDED NOT null (LIST count)`, `PROVIDED isJust (JUST count)` and `PROVIDED count EQUALS count` each draw it, and none draws anything once the placeholder is spelled `cnt` throughout (run on 2026-12-18, with a plain action type and a field `IS A NUMBER`).
  So does the same name in a later action under `HENCE` whose field holds a function, which is refused and also finds the placeholder as well as the function: spelling the placeholder `cnt` in both actions does not remove it, because `cnt` is then a number where the later field holds a function, and that is `check/type-mismatch` (run on 2026-12-18).
  Where the field holds a function or a `LIST OF` functions, or its type is a type parameter of the action's type that is not settled when the action is read, the name is not bound, because a binding at the field's type would be a second candidate of the function's own type: a later use of the function would be reported as a choice between the two, and a later argument that repeats the name would be refused against the binding.
  The rule's `GIVETH` settles the type parameter when it names a type that holds no function, because the head of the action is then read against the action type that the `GIVETH` names, before its arguments are (`inferRegulative`, `givenActionType` and `givenToHead`, `jl4-core/src/L4/TypeCheck.hs`, 2026-12-18; see the bullet on a parameterised action type below): with `GIVETH A DEONTIC Actor (Act OF NUMBER)` and a function `count`, `MUST hand count`, `pair count 5` and `pair 5 count` are all bound, in the rule, in a rule under `HENCE` and in an operand of `RAND` or `ROR` (run on 2026-12-18 with this change's build; before it the first two were not bound and each drew `check/ambiguous-identifier` for `__GT__`).
  It does not settle the type parameter where the `GIVETH` names a type that holds a function, or a type variable of the rule (`GIVEN a IS A TYPE` and `Act OF a`), or for the action of a rule that has no `GIVETH`, and there `MUST hand count` and `pair count 5` are not bound, as before, while `pair 5 count`, where the `5` settles the parameter, is bound (run on 2026-12-18, the same before and after).
  In an `RAND` with no `GIVETH`, the second operand is given the action type that the first made, and not the other way round: with `(PARTY buyer MUST hand 2 …) RAND (PARTY seller MUST hand count PROVIDED count > 0 …)` the refusal is alone, and with the operands the other way round it draws `check/ambiguous-identifier` for the operator as well (run on 2026-12-20).
  An action under the `HENCE` or `LEST` of such a rule is checked against the type of the rule, and gets the action type that the rule's own action made: `MUST hand 5 WITHIN 10 HENCE PARTY buyer MUST hand count PROVIDED count > 0` draws the refusal alone, where it drew `check/ambiguous-identifier` for `__GT__` as well, and so does the same with `LEST` and with an `RAND` as the follow-up (run on 2026-12-18).
  Where that type has a type variable of the rule in it, as `MUST hand v` has for a `v` of type `a` with `GIVEN a IS A TYPE`, the follow-up is not given it: `HENCE PARTY buyer MUST pair v count PROVIDED count > 0` draws the refusal and two `check/ambiguous-identifier` errors (run on 2026-12-18).
  Where the name is not bound it stays what it was written, a later use of it is the function, and one error is reported.
  A use in `LEST` is not changed: a placeholder is not in scope there, and a use of the name still draws the errors.
  Run on 2026-12-15 with the build of the change that bound the name, for `count`, for `max`, for a function of the file, for a function that a `WHERE` defines, for an input that is a function and for a name that is no field; and, where the field holds a function, for a function of the file used again in `PROVIDED`, applied after `HENCE`, named in two actions, in a `LIST OF` functions and in a type parameter left open (one error each).
  Before that change, ``MUST `ship units` count PROVIDED count > 0`` with `IMPORT prelude` gave `check/ambiguous-identifier` for the name, and a second one for the operator it was compared by, shown as `` `__GT__` ``.
  The name is bound whatever its spelling where the field's type is settled and holds no function, so a name that is not a field of any record is read the same way.
- **An operator is shown by its internal name.** A message that names an ambiguous operator prints its internal name, `` `__GT__` ``, `` `__PLUS__` ``, as the golden of `overloaded-ambiguous` and the tutorial page `doc/tutorials/getting-started/debugging-type-errors.md` show; this change does not alter it. After a refused name used in `LEST`, and for any other ambiguous operator, the message still prints it, on `main` and on `unstable`. Showing the surface spelling needs a spelling chosen for each operator, an altered golden and a rewrite of that page, and where a library or a file overloads an operator by writing its internal name (`prelude.l4` does), the message still has to tell an author what to define. It is left to a change of its own.
- **A record with a function field.** R7 reads a pinned value's type, and its slot's type, through the substitution, through type synonyms and through the arguments of a type application (a `LIST OF` functions, a `MAYBE` one). It does not read the field types of a record. A pinned value of a record type that has a function field, a `Handler` with `f IS A FUNCTION FROM NUMBER TO NUMBER`, checks, and the first `#TRACE` fails with `eval/unsupported-equality` (run on 2026-12-13). Decided by Claude 2026-12-13, pending Meng's review: the arguments of a type application are read and a record's field types are not; reading the fields is left for a change of its own.
- **A parameterised action type, instantiated at a function by the rule's `GIVETH`.** Where a rule is checked against a type, as the body of a function is against its `GIVETH`, and the action type that the type names holds no function and no type variable of the rule, the head of the action is read against that action type (`inferRegulative`, `givenActionType`, `checkActionPattern` and `givenToHead`, `jl4-core/src/L4/TypeCheck.hs`, 2026-12-18).
  A constructor at the head is unified with it before its arguments are read, all or nothing (`unifyOrLeaveAlone`): a head that does not fit leaves every variable as it was, and is reported as before.
  `inferExprGiven` gives a rule the type it is checked against in these places: as the follow-up of a `HENCE` or a `LEST`, in an `IF`, a `CONSIDER` or the body of a `WHERE`, and as the argument of a function whose parameter is a contract (all run on 2026-12-18).
  A rule inside `LIST (…)` or `JUST (…)` does not get it, because those are inferred and not checked against the type, and is read as before (run on 2026-12-18).
  An `RAND`, an `ROR` and a `BRANCH` unify the type they are checked against with the type they make, when it is the type of a contract that is given as above, all or nothing (`givenContractType`), and their operands or branches are checked against that; any other type is left to the check that follows, and reads as it did.
  The slot of an argument whose type is a variable of the action type is then read against the instantiation, as it is where the action type has no parameter.
  The party and the action of the rule stay fresh variables, and the unification with the rule's type that follows the check of the rule, which reports a type that does not fit, is unchanged.
  Where the action type holds a function it is not given.
  With `DECLARE Act OF a IS ONE OF hand HAS item IS AN a; handm HAS mitem IS A MAYBE OF a` and a rule `GIVETH A DEONTIC Actor (Act OF (FUNCTION FROM NUMBER TO NUMBER))`, `MUST hand bump` and `MUST handm (JUST step)`, with `bump` and `step` lambdas defined below the rule, check, and the first `#TRACE` stops with "Trying to check equality on types that do not support it" (run on 2026-12-14); `MUST hand bump` still checks on 2026-12-18.
  Without that test, `MUST hand bump` is refused as a value that cannot be compared, and `MUST hand (EXACTLY NOTHING)` against `Act OF (MAYBE OF (FUNCTION FROM NUMBER TO NUMBER))` is refused too, though that would compare, and a value that does not fit is reported at the argument and no longer on the whole definition (run on 2026-12-18 with the test removed).
  A pinned input whose type is the rule's own type variable (`GIVEN a IS A TYPE, v IS AN a` and `GIVETH A DEONTIC Actor (Act OF a)`), traced with a function, stops in the same way: the definition cannot refuse it short of refusing every pin of a type variable.
  Three tracked `.l4` files use a parameterised type as the action type of a rule: `not-ok/tc/action-name-refused-in-action-with-type-parameter.l4`, `not-ok/tc/action-function-where-action-holds-one.l4` (its fifth rule, with the type variable) and `not-ok/tc/deontic-action-type-mismatch.l4` (checked 2026-12-18 with `grep` for `DEONTIC` followed by a bracketed type, in `jl4`, `doc` and `jl4-core/libraries`).
  Decided by Claude 2026-12-18, pending Meng's review: the action type is not given where it holds a function, so that no rule that checks is refused by this change; giving it there too would refuse the first case above.
  Decided by Claude 2026-12-18, pending Meng's review: the action type is not given where it holds a type variable of the rule either, so that a refused rule gains no error: given, the refused name is bound at the type variable, and `MUST hand count PROVIDED count > 0` with `GIVEN a IS A TYPE` and `Act OF a` draws a second `check/ambiguous-identifier`, for `count` itself (run on 2026-12-18 with the test removed).
  Decided by Claude 2026-12-18, pending Meng's review: the rule's type is given to `RAND`, `ROR` and `BRANCH` as well as to a rule, so that a name refused in one of two parallel duties, or in a branch, is the one error there too.
  The top rule of a definition with no `GIVETH` has no type to give, and its action is read as before; an action under its `HENCE` or `LEST` is the case above.
  What a value that does not fit is reported as depends on whether the action type is known when the argument is read.
  A value that does not fit its field is reported at the argument, with both corrections of R7 when it is a name, bare or in brackets, and without them when it is a literal, an expression or a name written with `EXACTLY` (`"x"`, `(LIST label)`, `(EXACTLY label)`): a name of a text in a field `IS A NUMBER`, `MUST handm price` against `IS A MAYBE OF a`, and, with `pair HAS x IS AN a, y IS AN a`, the `label` of `MUST pair price label`.
  Where the `GIVETH` names a type with no function in it, that includes a value that fits its field and not the `GIVETH`'s type: `MUST hand price` and `MUST handm (JUST price)`, with `price MEANS 5` and `GIVETH A DEONTIC Actor (Act OF STRING)`, and the `label` of `MUST pair label price` with `Act OF NUMBER`, are reported at the argument, as `check/type-mismatch`, and the last at `label` alone.
  Before this change each of them was reported against the whole definition ("The type of this definition must match its type signature"), and the last also at `price`, which is the right value (run on 2026-12-14, and again on 2026-12-18).
  A `PROVIDED` that compares such a field with a value of another type, `n > 0` with `GIVETH A DEONTIC Actor (Act OF STRING)`, is `check/ambiguous-identifier` for the operator, as it is for an action type with no parameter, where it was the `check/type-mismatch` of the whole definition (run on 2026-12-18).
  Where the `GIVETH` type holds a function, a value that fits its field but gives the type variable another type is still reported against the whole definition, as before: `MUST hand price` with `Act OF (FUNCTION FROM NUMBER TO NUMBER)` (run on 2026-12-18).
  A head that does not fit the action type the rule is given, a constructor of another type, is reported against the whole definition as before, and so is a head that names something in scope and is no constructor: the goldens of `action-head-selector` and `deontic-action-type-mismatch` are as they were.
  Inside an `RAND` or an `ROR` the operands are checked against the rule's type, so an operand whose action does not fit is reported at the operand ("The first argument of RAND is expected to be of type"), where it was reported against the whole definition and at the other operand besides (run on 2026-12-18).
  That is so for an action type with no parameter too: `(PARTY 5 MUST give 1 WITHIN 10) RAND (PARTY seller MUST give 2 WITHIN 10)`, with `GIVETH A DEONTIC Actor PAct` and `give HAS amt IS A NUMBER`, is one error at the first operand, where it was two, the whole definition and the second operand (run on 2026-12-18).
  Where both operands do not fit, each is reported: `(PARTY 5 MUST give 1 WITHIN 10) RAND (PARTY 6 MUST give 2 WITHIN 10)` is two errors, one for each operand, where `main` reports one, on the whole definition, and the same two operands inside `LIST (…)`, which is not given the type, draw the one (run on 2026-12-20).
  In a `BRANCH` a branch that does not fit is reported at the branch, where it was reported against the whole definition: `BRANCH IF urgent THEN 5 OTHERWISE FULFILLED` is one error at the `5`, where it was two, the whole definition and `FULFILLED`, and a branch whose party is a number is reported at the branch (run on 2026-12-18, with a plain action type).
  Where both branches do not fit, each is reported: `BRANCH IF urgent THEN 5 OTHERWISE 6` is two errors, one at each branch, where `main` reports one, on the whole definition (run on 2026-12-20).
  A type that is not the type of a contract is not unified, so `GIVETH A LIST OF NUMBER` with an `RAND` draws the one error on the whole definition that it drew before (run on 2026-12-18).
  No file changed what `l4 check` prints: every `.l4` under `jl4/examples`, `jl4-core/libraries`, `jl4/tests-cli` and `doc` was checked with the build before this change and the build after it, and the output was the same for all 756, so no golden of an existing fixture changed.
- **Values refused though they would compare.** A pinned value whose type mentions a function only as a type argument that no field holds is refused: with `DECLARE Tag OF a HAS label IS A STRING`, a value of type `Tag OF FUNCTION FROM NUMBER TO NUMBER` compares as any `Tag` does (run on 2026-12-14 with a build that did not refuse it: `mark (Tag "x")` fulfils the rule and `mark (Tag "y")` does not). So is a name whose declared type is a `MAYBE OF` a function and whose value is `NOTHING` (the same build: `FULFILLED` for an event that gives `NOTHING`). The workaround is to write the constructor out, without `EXACTLY`: `NOTHING`, `EMPTY`, or a constructor with its fields, such as `Tag "x"` (run on 2026-12-14 with this change's build: `MUST try NOTHING` and `MUST follow EMPTY` are fulfilled by the matching event, and `MUST mark (Tag "x")` by `mark (Tag "x")` and not by `mark (Tag "y")`). A value of a type that does not mention a function does not fit such a slot, and is `check/type-mismatch`. Ruled by Meng 2026-12-14, as `unstable`'s copy of this page records in §4 R7: a value whose type mentions a function only as a type argument is refused, though it would compare. A value whose type is not yet fully known is refused when the known part of its type fits a slot that holds a function and an unknown part would stand where the slot holds one, though it would compare: `EXACTLY NOTHING` in a `MAYBE OF` a function, `EXACTLY (LIST)` in a `LIST OF` functions, a polymorphic value of the file (`` `no items` MEANS EMPTY ``) in a `LIST OF` functions, and `EXACTLY None` of a polymorphic type in a slot that is that type of a function. Where the known part does not fit the slot, `EXACTLY NOTHING` in a function slot, it is `check/type-mismatch`. The bare constructor (`NOTHING`, `None`, `EMPTY`) is a constructor pattern and is not refused.
- **A name below the rule, in a slot that does not hold a function.** A name with no signature defined below the rule has no type when the rule is checked, so in a slot that holds a number the rule draws the notice, and the mismatch is reported at the definition (`check/type-mismatch`), not at the action. Which rule the unification first reaches depends on the order of the rules: a rule above that has already used the name in a slot has given it a type, and the error then lands there. The mismatch at the definition, and at a later rule that uses the name in a function slot, name the type that earlier rule gave it (`NUMBER`), not the definition's own type (`pay bump`, then `scale bump`, with `bump` a lambda below both).
- **Any name below the rule, not only a lambda.** The refusal by the slot reads any name with no signature defined below the rule. A number defined below the rule (`seven MEANS 7`), in a slot that holds a function, is refused as a value that cannot be compared, where it is a type mismatch once its definition is checked; the advice to pin something that can be compared does not fit a number.
- **A residual printed outside its scope.** `l4 run` prints a residual obligation without the rule's inputs in scope, so `MUST pay fee`, where `fee` is the rule's input, reads at the top level of a file as a placeholder. Before this change `main` printed `EXACTLY fee`, which read the same way in both places. The printer is not changed for this.
- **`jl4-mlir` and a compared value in a `CONSIDER` branch.** The `PatExpr` case of the pattern lowering in `jl4-mlir/src/L4/MLIR/Lower.hs` treated every compared value as a pattern that matches, for `WHEN EXACTLY (…)` and for the bracketed spelling of R2 that this change adds. It now marks the export `supported: false` instead, and a last `WHEN` branch with no `OTHERWISE` is tested, as on `unstable` (commit b3c543df19, "jl4-mlir: fail loud on silent always-match patterns + overload collisions"); `jl4-mlir-test` has a case for each. The other parts of that commit, string-literal patterns, unresolved constructor tags and overload collisions, are not carried here. `jl4-mlir` is not on the production path.
- **A call of a mixfix rule whose first item is a constructor or a field selector.**
  In an action argument, a bracket that starts with a constructor and has a word of a rule after it, ``(Red `mixed with blue`)``, is refused (`check/not-a-function`, with `check/action-pattern-not-comparable` for the rule's word), though the same text is a call in an expression.
  The exception is a bracket that the pattern parser cannot read, such as ``(Red `mixed with` o's colour)``, which is read as an expression and works.
  A bracket that starts with a field selector, ``(total o `plus` 1)`` or `(total o)`, is refused too (`check/unknown-identifier`, and for a rule's word `check/action-pattern-not-comparable`).
  They are not read as calls, because the head of such a bracket goes to `inferPatternApp` before `patternAsExpr` is reached, and every case tried that the pattern parser reads is refused with an error.
  The call can be written with `OF` and the rule's canonical name, ``(`_ mixed with blue` OF Red)``, and a call on a field of an input as a genitive, ``(o's total `plus` 1)``.
  `EXACTLY` before such a bracket draws the warning that keeps the keyword (R3, third form).
  The cases are in `not-ok/tc/action-bracket-starts-with-constructor.l4` and `ok/regulative-exactly-call-keeps-keyword.l4`.
- **A call that starts with a name that refers to something and has an argument written with `FOLLOWED BY`.**
  In an action argument, `(sumList (price FOLLOWED BY ns))`, where `sumList` is a function of the file and `price` and `ns` are inputs, is refused (`check/unknown-identifier`: it could not find a definition for `sumList`), though the same text is an application in an expression.
  So is a call of a rule with words of its own that has such an argument, ``(price `prepended to` (fee FOLLOWED BY ns))``, in which `price` is read as a function applied to the rest.
  `patternAsExpr` has no expression for a pattern `FOLLOWED BY` (it returns `Nothing` for `PatCons`), so the bracket goes to `inferPatternApp`, which looks for a constructor.
  A `FOLLOWED BY` on its own, `(price FOLLOWED BY ns)`, is a pattern and works, and so does the call with a name that stands for the list, `(sumList whole)` with `whole MEANS price FOLLOWED BY ns` in a `WHERE`.
  `EXACTLY` before such a bracket draws the warning that keeps the keyword (R3, third form), and its text offers the same way out.
  Decided by Claude 2026-12-20, pending Meng's review: a `FOLLOWED BY` inside an applied bracket is not read as an expression (`patternAsExpr` gives none), so such a bracket stays a limit and the warning keeps the keyword.
  Mapping `PatCons` to the expression's `Cons` in `patternAsExpr` would read the call; that is not done here.
  The cases are in `ok/regulative-exactly-call-keeps-keyword.l4`.
- **A juxtaposed call whose head is typed through a type synonym.**
  A bracket without `OF` is read as `main` reads the same text in an expression, and `main` does not see through a type synonym when it decides whether a name can be applied to what follows (`applies` in `phraseOutcome`, `jl4-core/src/L4/TypeCheck.hs`): that is issue #1148.
  So `(g five)`, where `g` is an input declared `IS AN Applier` with `DECLARE Applier IS A FUNCTION FROM … TO …`, reads as `five` applied to `g`, which is what the expression `g five` gives.
  And `(f price)`, where `f` is typed through a synonym and `price` is defined with no signature, is refused as `check/not-a-function`, as the expression `f price` is.
  A bracket written with `OF`, `(g OF five)` or `(f OF price)`, is read as the application it says, and is the way to write the call until the issue is fixed: `ok/regulative-reference-of-form.l4` holds both.
  This change does not fix `applies`, which is #1141's reading and is reported against `main`; a fix reaches the expression and the bracket together.

---

**Status on `unstable`: BUILT and MERGED — #407 (`cb07560d9`, 2026-09-16) and #409 (`7161f864d`, 2026-09-16). The keyword's
removal, ruled for 2026-10-01, is DEFERRED (§10.1, 2026-09-30).** The build was verified at `41809c4d`
(2026-09-16), as described below. §1's ruling is Meng's and is unchanged
since he gave it on 2026-09-16. R1–R7, the corpus sweep, the printer change and the docs/skill
rewrite (§4 onward) are built and committed on `lang/action-binder-reference`, verified green by
`etc/verify-branch.sh` (full, not `--quick`) at this commit — nothing below describes a plan. Every
claim about the tree was checked against `41809c4d` (base `unstable` @ `11b7534b`) on 2026-09-16
unless a different tree is named beside it. Appendix A's measurements were re-taken at `11b7534b` in
Phase A and supersede the `95dcd92d` design-memo numbers this section carried before the build; A.1
records the small delta (canon vendoring landed between the memo and this base).

Branch on `unstable`: `lang/action-binder-reference`.

---

## 1. The ruling

Meng, 2026-09-16, three marks in one sitting. First the question that opened it:

> _"when we were inventing EXACTLY syntax we must have discussed the possibility of defeating
> shadowing by the obvious technique of: if the variable is already in the symbol context, then
> bind to that, else let it be free; that way there would be no need for EXACTLY and the whole
> bug class gets eliminated. can you surmise why we ended up with explicit EXACTLY?"_

Then, after a lexical-only version of that rule was put to him with before/after examples:

> _"Ok. This sounds good. Let's spec the work and include the rewrite of the existing corpus
> accordingly together with resetting goldens."_

Then the sharper question, which is the one this spec answers:

> _"I suppose there's no way to get rid of the EXACTLY keyword entirely and have the system just
> do the right thing at each instance? The principle I have in mind is that, if we know enough to
> call it an error, we know enough to correct the error."_

And the decision, on the recommendation in §4:

> _"I take your recommendation. Write the spec to this recommendation and launch Opus and Sonnet
> agents to execute."_

**What is ruled:** a bare name in a deontic action pattern refers to the thing it names when it
names anything, and is a fresh wildcard only when it names nothing (or only a field selector).
Expressions are admitted in pattern position without a keyword. `EXACTLY` is deprecated, not
removed: it still parses, still means what it meant, and warns with its replacement. The `EVERY`
rebind error is retired. The corpus is swept and its goldens reset in the same PR. Whether the
same rule extends to `CONSIDER` is decided by measurement (§4 R6), not here.

**The principle, stated as the design rule:** wherever the checker could emit "you almost
certainly meant the reference, write `EXACTLY`", it instead takes the reference. A diagnostic
survives only where the checker genuinely cannot pick the correction (§4 R7).

---

## 2. The defect

The action after `MUST`/`MAY`/`SHANT`/`DO` is parsed as an ordinary pattern, the same production
`CONSIDER … WHEN` uses (`jl4-core/src/L4/Parser.hs:2811-2851`). A bare name in argument position
becomes `PatApp n []`; the checker tries constructor resolution and otherwise makes a **fresh
binder** with no lookup of `n` in the term environment (`TypeCheck.hs:3631-3632`, then
`inferPatternVar` at `:3653`). At run time a `PatVar` binds the scrutinee unconditionally
(`EvaluateLazy/Machine.hs:2564`); a `PatExpr` is evaluated and compared for equality (`:2576`).

So this, from the reference manual's own example (`doc/reference/regulative/deontic-example.l4:80`):

```l4
GIVEN price IS A NUMBER
GIVETH A DEONTIC Actor Action
`sale contract` MEANS
    PARTY Seller
    MUST `deliver goods` "merchandise"
    WITHIN 14
    HENCE
        PARTY Buyer
        MUST `pay invoice` price
        WITHIN 30
```

is `FULFILLED` when the buyer pays 1 (measured: memo §1.4 and §2.3, probe `de.l4`). `price` in
the action is a new name matching any amount; the `GIVEN` is silently shadowed; the file checks
clean and exits 0. The only observable is a wrong verdict. Upstream issue **smucclaw/l4-ide#955**
(2026-09-07) states the same hazard for `PARTY p MUST Sign p`.

The memo counted 34 argument-position binders spelled like a local or same-module name; 33 are this
bug, the 34th is the negative fixture for the `EVERY` error; 0 are deliberate shadowing. A further
26 binders are spelled like a **field selector** of the action's own record (`Pay Alice \`Ms Ng\`
amount`); every one is a deliberate wildcard named after the slot it fills. Appendix A has the
tables.

---

## 3. How the keyword got here

Recorded so the next reader does not assume the marker was a considered choice for deontics.

- **2025-05-06, upstream #390 "contracts".** Actions became patterns,
  inheriting `CONSIDER`'s pattern language: a lowercase name always binds. The corpus of the day
  pinned a value with a guard — `MUST payment fine PROVIDED fine = 10` in `ok/contracts.l4`.
- **2025-06-03, upstream #524 "[chore] allow the use of the EXACTLY keyword".** Added
  `TKExact`, `patExpr`, `PatExpr`, and `inferPattern (PatExpr …)`, as a **general** pattern-position
  expression: the same commit added `CONSIDER 5 WHEN EXACTLY 3`. The `contracts.l4` guard was
  rewritten to `MUST EXACTLY payment fine WHERE fine MEANS 10`. A chore-grade PR: the minimal
  escape hatch, not a deontic design decision.
- **2026-06-24, `34a7c1c5` "deontic MUST/MAY action checks its declared type, not a fresh
  binder".** The first step in this spec's direction, taken at the **head** position only:
  `checkActionPattern` (`TypeCheck.hs:2204-2212`) treats a bare action name that resolves to an
  in-scope non-constructor term as a reference. Its comment names the footgun in terms. It was safe
  to stop there because the head has a declared expected type, so an accidental capture surfaces
  as a type mismatch; an argument slot gives no such net.
- **2026-09-07, `QuantifierVariableRebound`** (`TypeCheck.hs:1975`, message `:6033-6045`). The
  `EVERY` build met the same hazard for the roll variable and chose a third path: refuse, and tell
  the author to write `EXACTLY t`. Its message is the checker naming the correction it declines to
  make — the sentence Meng's principle in §1 is aimed at.

Meng's reading of this history (2026-09-16), recorded as his surmise and not verified with either
author: _"I have to imagine that [the two authors] had vague plans to eventually move in this
direction but lacked the round tuits at the time to grind out the work needed. Especially when
there were competing priorities."_ The record is consistent with it — a chore-labelled escape
hatch, then a year later the head-position rule with a comment that reads as the first instalment
— but that is all the record says.

---

## 4. The rule

### R1. A bare name in an action argument position resolves in this order

For `PatApp n []` in any argument position of a regulative action pattern (and, unchanged, at the
head — `checkActionPattern` already does this for arity 0):

| `n` resolves to                                                                                                 | reading                                                          |
| --------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------- |
| any data constructor                                                                                            | constructor pattern (unchanged)                                  |
| a **lexical local** — GIVEN, lambda parameter, WHERE/LET local, outer action binder, CONSIDER or EVERY variable | **reference** (`PatExpr (Var n)`), type-checked against the slot |
| any other in-scope term that is not a selector — same-module top-level, section-level, `ASSUME`d, **imported**  | **reference**, plus the R5 notice                                |
| only `Selector` / `ComputedSelector` candidates, or nothing                                                     | fresh binder (unchanged)                                         |

The checker can already tell lexical from module-level: `extendKnownMany` marks its bindings in
`CheckEnv.localBindings` (`TypeCheck/Types.hs:727`, `:1981-1987`, whose comment lists "parameters,
WHERE/LET, pattern variables, type variables"), and `extendKnownGlobalMany` (`:1989`) does not.
`TermKind` (`Syntax.hs:795-803`) alone is **not** the discriminator: a WHERE local and a top-level
`MEANS` are both `Computable`. Use `localBindings` for the lexical row and `TermKind` for the
selector carve-out.

Why imports are references and not wildcards: under a deprecated `EXACTLY`, `MUST Pay
importedLandlord` with the import treated as "not in scope for this purpose" would be a silent
wildcard — the defect of §2 reintroduced for one class of name. The rule is uniform: **a pattern
name never silently shadows anything in scope.** Selectors are the one carve-out because a
selector is a function and can never be the intended value in an action slot; all 26 corpus
sites of that spelling are deliberate wildcards (Appendix A.4).

Overloading: a name with both a constructor and a term candidate keeps constructor semantics
(unchanged from `namesNonConstructorTerm`, `TypeCheck.hs:2218`). A lexical local whose type does
not fit the slot is a type error, not a fallback to a wildcard (§4 R7).

**CORRECTED 2026-09-16 (Phase E review, Phase F build): the selector carve-out is an ARGUMENT
rule, and the parenthetical above — "and, unchanged, at the head" — was false of the build as first
written.** Base's head rule (`namesNonConstructorTerm`, `34a7c1c5`) counted a selector as a term,
so `PARTY Buyer MUST amount`, where `amount` is a field of the action's own record, was a reference
and failed the head's declared type. Applying row 4 at the head as well turned that compile error
into a fresh name at the head — and a fresh name at the head matches **every** action, so
`PARTY Buyer MUST amount` was discharged by `ship 3`, silently, with `Check succeeded`. The
carve-out now applies only where its evidence was gathered (the 26 argument-position wildcards of
Appendix A.4); at the head a selector-spelled name stays a reference. Fixture:
`jl4/examples/not-ok/tc/action-head-selector.l4`.

**ADDED 2026-09-16 (Phase E review, Phase F build): `ASSUME`d referents are ruled IN, deliberately,
and the run-time failure is accepted.** R1's third row lists `ASSUME`d terms as references, and
under it `ASSUME price IS A NUMBER` + `MUST pay price` fails at the first `#TRACE` with "trying to
check equality on types that do not support it" where base answered `FULFILLED`. That is the right
trade and it is not a defect: base's answer was a silent wrong verdict (the wildcard of §2), and an
uninterpreted term does not evaluate anywhere else either (CLAUDE.md §5). A loud failure replaces a
quiet wrong one. Function-typed referents are the case that _is_ refused, at check time — see R7.

### R2. Expressions are admitted in pattern position without a keyword

Anything in pattern position that is **not** a name, a literal, a constructor application, a cons
or a parenthesised pattern is an expression, evaluated and compared for equality — what `PatExpr`
does today. Literals already work without the keyword: measured 2026-09-16 with the
binary built from `lang/r5-field-opening` (base `0b640727`), `MUST pay 100` stays pending on `pay 1`
and is fulfilled by `pay 100`, and `CONSIDER 3 WHEN 3` matches only 3 (probe `lit3.l4`). Arithmetic
does not: `MUST pay (price PLUS 50)` is a parser error, `unexpected PLUS` (probe `lit.l4`). The
build re-measures both on this branch's own binary.

Acceptance cases for the grammar: `MUST pay (price PLUS 50)`; `MUST Deliver (t's landlord) what`;
`MUST pay (Money 1000 "USD")` (already a constructor pattern; must keep working);
`MUST Receipt landlord t (amount MINUS 5)`. Inside a constructor application an expression argument
is a `PatExpr` argument. The parser tries the pattern reading first and takes the expression
reading only where the pattern reading cannot apply; the build reports where backtracking was
needed and what it costs. (What it turned out to cost, and how that cost is now bounded: A.7.)

### R3. `EXACTLY` is deprecated, not removed

`EXACTLY e` still parses to `PatExpr e` and means what it means today. The checker emits
`CheckWarning (DeprecatedExactly …)` — the `DeprecatedAssume` shape (`TypeCheck/Types.hs:279`,
severity `SWarn`, LSP `Deprecated` tag) — whose text gives the exact replacement: for a name
operand, drop the keyword; for an expression operand, drop the keyword and keep the parentheses.
~~Dropping the keyword is always meaning-preserving under R1/R2: an operand that resolves to nothing
is already an error today (`not-ok/tc/every-unbound-variable.l4`), and one that resolves only to a
selector is already a type error, so no surviving `EXACTLY` operand can become a wildcard.~~

**CORRECTED 2026-09-16 (Phase A2 measurement, Phase B build).** That sentence is false for one
class of operand, and it is false in the direction that matters. An operand resolving to nothing
_is_ an error today — but the error is `could not find a definition`, and under R1 dropping the
keyword replaces that error with a **fresh wildcard that matches anything**, which is the §2 defect
itself. The reasoning confused "already an error" with "still an error afterwards".

So the warning is conditional, and `DeprecatedExactlyInfo.advice` is an `ExactlyAdvice`
(`jl4-core/src/L4/TypeCheck/Types.hs`, computed by `exactlyReplacement`,
`jl4-core/src/L4/TypeCheck.hs`). For a bare-name operand whose R1 reading is `ReadsAsBinder` — it
names nothing in scope, or only a field selector — the warning still says the keyword is being
retired but **does not offer the drop**, and says instead that dropping it would change what the
rule requires. Every other operand class is safe and gets its pasteable line: a literal is already
a literal in pattern position, a constructor is already a constructor pattern, and a reference is
what `EXACTLY` meant.

Phase A2 measured the corpus: **one** site is in the unsafe class,
`jl4/examples/not-ok/tc/every-unbound-variable.l4:11`, which is the fixture for that very error and
which §5.1 already keeps. So the sweep is unaffected; what changes is that the checker can no
longer mislead a future author into the defect.

**CORRECTED AGAIN 2026-09-16 (Phase E review, Phase F build): there are TWO unsafe classes, not
one, and the second one type-checks either way.** A bare-name operand that names a data constructor
**as well as** a value reads differently with the keyword and without it: `EXACTLY n` evaluates `n`
as an expression and finds the value, while the bare name takes R1's first row and is the
constructor pattern. Measured on `jl4/examples/ok/regulative-exactly-constructor-overload.l4`, with
the `GIVEN red` supplied as `green`: `MUST paint (EXACTLY red)` is discharged by `paint green` and
`MUST paint red` is not. The warning was recommending that exact edit, on a file `l4 check` called
clean before and after — the §2 defect shape, introduced by the migration advice itself. So
`ExactlyAdvice` has a third case, `KeepItShadowedByConstructor`, whose message names the collision
and asks for a rename. `actionNameReading` tells the two constructor readings apart
(`ReadsAsConstructor` / `ReadsAsConstructorShadowingTerm`); the pattern semantics of both are
unchanged, the distinction exists only so the advice can be honest.

Compound operands were checked and are safe as they stand: `prettyLayout` prints an application in
its `OF` form (`Money OF amt`), which the pattern production cannot read, so a pasted replacement
cannot fall back into a constructor pattern with fresh names.

The prerelease shelf ships `unstable` to outside users (CLAUDE.md §1), so removal of the keyword is
a **separate ruling** for Meng, after at least one shelf cut with the warning live (§10).

### R4. `QuantifierVariableRebound` is retired

Under R1, `EVERY Tenant t MUST Sign t` means the member; the error's message ("this would be a
fresh name matching anyone") would be false. Remove the check at `TypeCheck.hs:1973-1975`, the
constructor, the message, and the `EVERY.md` paragraph that documents it. Its fixture
`jl4/examples/not-ok/tc/every-rebinds-variable.l4` moves to `jl4/examples/ok/every/` as a positive
fixture with a trace in which a stranger's signature does **not** discharge the member's duty and
the member's own does.

### R5. A notice, never a request, for non-lexical captures

When R1 takes the third row — a pattern name referring to a top-level, section-level, `ASSUME`d or
imported term — the checker emits a `CheckInfo`-severity notice naming what was referred to and
where it is defined, in the `ActionPatternReference` shape (`SInfo`; `jl4-core/src/L4/TypeCheck/Types.hs:205-217` —
not `SuspiciousBinderPattern`, an older, unrelated shape this section named before the
implementation settled). It asks the drafter for
nothing. Its job is the one thing no marker-free design can make loud: a top-level name added
later that captures what used to be a wildcard. It does not fire for lexical locals (that reading
is unambiguous and the corpus is unanimous) and not for constructors. The build reports how many
fire over the swept corpus; if the count is noisy, the severity is Meng's to lower, not the
build's.

**NARROWED 2026-09-16 (Phase E review, Phase F build): arity-0 only.** R1's applied form — a head
that names something in scope and takes arguments, `(`Forfeiture Reason` `award state`) — was also
drawing the notice, whose text ("refers to … rather than introducing a new name of its own", "a
placeholder that matches anything") is false of an applied head: it could never have introduced a
name, and base refused the same text outright with "I could not find a definition". Three of the 26
notices in the goldens were that class, all in `legal/ceo-performance-award.l4`(:360, :364, :415),
and they are gone. Measured after the fix —`grep -rc "rather than introducing a new name of its own" --include=\*.golden .`— **19** notices
remain over the whole corpus, every one of them a name that really could have been a placeholder.
(Two of the difference are not this narrowing: restoring`ok/regulative-exactly-later-argument.l4`
to the keyword turns two of its notices into deprecation warnings.) That is the count for Meng's
severity question in §10.2.

**Phase D's raw count, which the golden-grep figure above undercounts and explains why.** Before
the arity-0 fix, `l4 check` over every one of the 1066 tracked `.l4` files (not only the goldened
subset — `etc/`'s scratch `count-notices.sh`, on the pre-fix snapshot `l4-diff`) found **72** R5
notices across 21 files, and **1** deprecation warning (the kept `not-ok/tc/every-unbound-variable.l4`
fixture; at that point in the build `ok/regulative-exactly-later-argument.l4` had not yet had its
keyword restored, so its would-be deprecation warnings were still counted as R5 notices — 7 of the
72). Per file: `doc/reference/regulative/every-example.l4` 4 · `every-run-example.l4` 3 ·
`doc/tutorials/obligations/several-parties.l4` 3 · `jl4/examples/legal/ceo-performance-award.l4` 3 ·
`jl4/examples/legal/promissory-note.l4` 3 · `jl4/examples/not-ok/tc/every-join-under-party.l4` 1 ·
`jl4/examples/ok/every/barrier.l4` 1 · `fork.l4` 2 · `nested.l4` 2 · `rand.l4` 1 · `run-barrier.l4` 1 ·
`run-fork.l4` 2 · `run-in.l4` 1 · `jl4/examples/ok/regulative-exactly-later-argument.l4` 7 ·
`jl4/examples/ok/regulative-reference-outer.l4` 2 · `jl4/experiments/jerseyCharities2-tests.l4` 13 ·
`jl4/experiments/jerseyCharities2.l4` 13 · `promissory-note-amount.l4` 3 · `promissory-note-list.l4` 1 ·
`promissory-note-tracking.l4` 3 · `safe-post-new.l4` 3.

Of the 72, **13** are the applied-call-head reading this section's own "NARROWED" fix removes, and
the fix's effect is wider than the 3 (ceo-performance-award) already counted above: re-checked
directly against the branch binary (`41809c4d`), `jl4/experiments/jerseyCharities2.l4` and its
`-tests` twin each drop from 13 notices to 8 (5 removed each; sites `:858 :912 :913 :921 :1031`,
e.g. `commencement` inside `(addDays commencement 28)`, itself one argument of an outer
`RequiredStepsNotice` application), and `ceo-performance-award.l4` drops from 3 to 0 — 5+5+3=13,
confirmed by direct measurement, not by repeating the earlier count. Neither `jerseyCharities2.l4`
nor its `-tests` twin is under a goldened glob (`jl4/experiments/` is in none of `jl4-test`'s globs,
CLAUDE.md §3.1), which is why their 26 combined notices never reached the `*.golden` grep this
section's "19" is based on: the raw, whole-corpus count and the golden-text count are measuring
different populations, not disagreeing about the same one.

### R6. `CONSIDER` is measured first and extended only if its numbers look like the deontic ones

`CONSIDER … WHEN` shares the pattern language, and R1 could be applied there by the same code.
It is **not** applied by this spec. Two reasons. The memo's survey covered deontic actions only.
And in `CONSIDER` a pattern that becomes a `PatExpr` changes exhaustiveness analysis — commit
`14b380bc` (2026-07-03) stands pattern analysis down for `CONSIDER`s with literal or expression
patterns — which feeds the DMN lowering and the GuardedRows normaliser. Phase A runs the survey
over `CONSIDER` binders with the same scope model. **Criterion to extend:** every binder that
collides with a lexical local or same-module term is, on reading the file, intended as a
reference, and none is a deliberate shadowing wildcard. If the count is zero or the criterion
holds, the build applies R1–R3 to `CONSIDER` in the same PR and records the numbers here. If any
site is a deliberate wildcard, the rule stays deontic-only, `EXACTLY` stays undeprecated in
`CONSIDER`, and the site list goes to §10 for Meng.

**DECIDED 2026-09-16 (phase B, commit `b8f2dc3b`, 2026-09-16), by the criterion above: DEONTIC-ONLY.** R1 and R3 are
**not** applied to `CONSIDER`; `EXACTLY` stays undeprecated there and remains the only way to pin a
bare name in a `WHEN`. R2 is not limited to actions, because one production reads both: a bracketed
expression in a `WHEN` is also compared with the scrutinee as a value, as `EXACTLY` would compare it
(run on `main` with this change and on `unstable`; before R2 it was a parse error).

Phase A1 measured, at base `11b7534b`, with the same scope model as the deontic survey: 993
`CONSIDER` nodes, 2303 branches, 1094 branch bare-name binders, **57** colliding with an in-scope
term — 35 selector-only, **22 local-or-module** (18 `GIVEN`, 4 `import`; none from a desugared
multi-clause `DECIDE`). The numbers are in Appendix A.5.

The criterion asked whether every colliding binder is, on reading the file, intended as a
reference. It is not — **all 22 are deliberate wildcards**, and several would break outright:

- **The `Maybe`-unwrap idiom, 8 sites** (`jl4-core/libraries/prelude.l4:481, 493, 504, 533` and
  their `thailand-cosmetics/prelude.l4` copies at `405, 417, 427, 454`). `fromMaybe default x`
  is written `CONSIDER x WHEN NOTHING THEN default WHEN JUST x THEN x`: the inner `x` rebinds to
  the **unwrapped payload**, and the arm body needs that payload, not the outer `MAYBE a`. Under
  R1 the inner `x` would refer to the scrutinee, making the arm an equality test `x == JUST x` —
  a self-referential type error that breaks `fromMaybe`, `maybe`, `orElse` and `maybeToList`, i.e.
  the standard library.
- **The mnemonic payload name, 7 sites** (`prelude.l4:691, 692`; `ok/datatypes.l4:68, 69, 78`;
  `ok/nlg_decide3.l4:15, 17`, plus `thailand-cosmetics/prelude.l4:600, 601`). `either left right x`
  writes `WHEN LEFT a THEN left a` where the outer `a` is a **type variable**. An equality reading
  is not even meaningful — you cannot compare a value to a type — so the collision is with
  something that could never have been the intended referent.
- **`Restart at`, 2 sites** (`jl4-core/libraries/hierarchy.l4:257, 267`). The binder `at` shadows
  both prelude's list-indexing `at` and the module's own `Restart.at` selector, and the arm
  computes `at PLUS 1` on the constructor's own NUMBER payload.
- **`count`, 2 sites** (`jl4/experiments/safe-post.l4:173, 451`), same shape.
- The remaining site (`jl4/experiments/base-money.l4:23`) is the same unwrap idiom.

The asymmetry is worth stating because it is the reason the two positions get different rules. A
`CONSIDER` pattern **destructures**: rebinding a name to a payload of a different type is the
idiom, and the scrutinee is right there on the same line, so the reader can see what is being taken
apart. A deontic action pattern does not destructure anything the reader can see — there is no
scrutinee in the text, only a future event — so a name there has nothing to be "the payload of",
and a silent rebind has no local evidence at all. The same syntax is doing two different jobs.

Per R6 this is not fallout for §10: the criterion was applied and it decided. What is left open is
whether `CONSIDER` should ever get a **different** treatment (for instance, a notice when a branch
binder shadows a same-typed lexical local), which is a separate question this spec does not open.

**RULED 2026-09-16 (Meng), superseding the deontic-only outcome above for the sunset:** _"regarding removing
the keyword from CONSIDER: ruling: remove it everywhere and spell a pinned name as a guard, with two corpus
sites to rewrite."_ So on 2026-10-01 the keyword leaves `CONSIDER` too (that date is deferred; see §10.1). Measured the same day on this tree:
`CONSIDER` arms have **no guard production** (`Syntax.hs`: `BranchLhs = When Pattern | Otherwise`; the parser's
`branch` reads `WHEN <pattern>` or `OTHERWISE`; `CONSIDER.md` is silent), and the two corpus sites are degenerate —
`ok/contracts.l4:56` `WHEN EXACTLY 3` (a literal already pins) and `ok/consider-exactly-enum.l4:14`
`WHEN EXACTLY red` (`red` is a constructor) — both become the bare pattern with the same meaning, and the enum
file's regression purpose (an expression pattern mid-match vs. exhaustiveness) is re-pointed at a literal. The
general case, a pinned **non-constructor name** in a `WHEN`, has zero corpus uses. **Recommendation, awaiting
Meng's confirmation of the spelling:** a new production `WHEN <pattern> PROVIDED <cond> THEN …`, mirroring the
action guard that already exists (`MUST payment price PROVIDED price >= 20`, `ok/contracts.l4:13`): a failed guard
falls through to the later arms (a nested `IF` cannot), a guarded arm counts as non-covering for exhaustiveness,
and the keyword is already lexed. To land before 2026-10-01 (deferred; see §10.1), ahead of the removal PR. The removal PR then deletes
the lexer/parser/printer/warning code, rewrites the two sites, deletes the eight warning fixtures, and turns the
docs' deprecation notes into "removed 2026-10-01".

### R7. What remains an error, and why the principle does not reach it

A reference whose type does not fit the slot — `GIVEN amount IS A NUMBER` and `MUST Deliver amount`
where `Deliver`'s field is a `Thing` — is a type error with two possible corrections (a wildcard
that wants a different spelling, or an action whose type is wrong), and the checker cannot pick.
This is the same trade `checkActionPattern`'s comment already records for the head position.
The message should say both corrections.

**EXTENDED 2026-09-16 (Phase E review, Phase F build): a pinned value that cannot be COMPARED is
the second error, for the same reason.** An action holding a value accepts only events carrying
that same value, which is an equality test, and a **function** has no equality. So
`GIVEN g IS A FUNCTION FROM NUMBER TO NUMBER` with `MUST apply g` can never match anything: base
made it a wildcard and answered `FULFILLED`, and R1 as first built type-checked clean and then died
at the first `#TRACE` with "trying to check equality on types that do not support it", naming
neither `g` nor the slot. It is now `ActionPatternNotComparable`, raised at check time, in argument
position only — at the head a function-typed action already fails the rule's declared
`DEONTIC OF …` type, and that message is the better one. Both spellings are refused, because
`EXACTLY g` and the reference R1 synthesises are the same pinned pattern. The two corrections it
names are R7's two. Fixture: `jl4/examples/not-ok/tc/action-pinned-function.l4`.

Note what is **not** carved out. Extending R1 row 4 to every function-typed referent would have
kept those files running, by making the name a silent wildcard — which is the trade §2 exists to
refuse. The selector carve-out survives on evidence (26 corpus sites, all deliberate wildcards),
not on the fact that a selector is a function.

**What review changed.** Three findings from the Phase E review were reproduced against the
pre-fix snapshot (`l4-diff`) and fixed in Phase F; each is verified here against the built tree,
not just described:

- **HIGH — the `EXACTLY` deprecation warning recommended a replacement that silently changes the
  rule's meaning, for an operand naming both a constructor and a term.** Reproduced with
  `jl4/examples/ok/regulative-exactly-constructor-overload.l4` (`GIVEN red` supplied as `green`):
  `paint (EXACTLY red)` is `FULFILLED`, but the warning's own recommended edit, `paint red`, reads
  under R1's first row as the _constructor_ pattern and is not — the §2 defect, reintroduced by the
  migration advice itself. Fixed by telling the two constructor readings apart:
  `ActionNameReading` gained `ReadsAsConstructorShadowingTerm` (`jl4-core/src/L4/TypeCheck.hs:2263-2287`),
  returned by `actionNameReading` (`TypeCheck.hs:2306-2321`) exactly when a name has both a
  `Constructor` candidate and a non-selector value candidate — pattern semantics are unchanged,
  since `inferPattern` still treats it as `ReadsAsConstructor`. `DeprecatedExactlyInfo`'s
  `replacement :: Maybe Text` became `advice :: ExactlyAdvice` (`jl4-core/src/L4/TypeCheck/Types.hs:323-363`)
  with three cases — `DropTheKeyword` / `KeepItUnresolved` / `KeepItShadowedByConstructor` — the
  third naming the collision and asking for a rename, with its own message
  (`TypeCheck.hs:6457-6465`). Golden: `jl4/examples/ok/tests/regulative-exactly-constructor-overload.golden`.
- **MEDIUM — the printer re-emitted a pinned name bare even where the same overload made that a
  different pattern.** `printActionPattern` printed `paint (EXACTLY red)` as `paint red`, changing
  which colour discharges the obligation on re-parse — a residual round-tripping into a different
  meaning while the round-trip property (parse → print → parse → type-check) stayed green, the
  same §3.2.1 shape the evaluation differential exists to catch by hand. Fixed by provenance
  rather than by scope: `printPinned` (`jl4-core/src/L4/Print.hs:1043-1052`) keeps the keyword,
  parenthesised, for any `PatExpr` whose own annotation carries the `EXACTLY` token, and prints
  bare only for one the checker itself synthesised — sound because R1 only synthesises a `PatExpr`
  for a name it has already resolved to a non-constructor, so the bare print re-parses to the same
  reference. `exactlyKeywordRange` moved from `TypeCheck.hs` to `jl4-core/src/L4/Syntax.hs:809-828`
  so the checker and the printer read one definition.
- **MEDIUM — R1 turned a wildcard into an equality test against a value that has no equality, for
  function-typed slots.** `GIVEN g IS A FUNCTION FROM NUMBER TO NUMBER` with `MUST apply g`: base
  made `g` a silent wildcard and answered `FULFILLED`; R1 as first built type-checked the file
  clean and then died at the first `#TRACE` with "trying to check equality on types that do not
  support it," naming neither `g` nor the slot. Fixed with a new check-time error,
  `ActionPatternNotComparable (Expr Name) (Type' Resolved)` (`TypeCheck/Types.hs:219-225`, `rangeOf`
  at `:586`), raised in `inferPattern`'s `PatExpr` case (`TypeCheck.hs:3907-3926`) when the pinned
  expression's inferred type is a function type and the position is `InActionArgument` — covering
  both an author-written `EXACTLY g` and the reference R1 synthesises, since both produce the same
  `PatExpr`. Fixture: `jl4/examples/not-ok/tc/action-pinned-function.l4`.

Two more Phase E findings are recorded next to the rule tables they correct, rather than repeated
here, per `CLAUDE.md`'s "a decision is recorded in its owning document": R1's selector carve-out is
an argument-position-only rule (above, "CORRECTED"), and R5 fires at arity 0 only (§4 R5,
"NARROWED"). All five are why the CORRECTED/EXTENDED/NARROWED markers are spread through §4, §5 and
§6 instead of collected in one diff.

---

## 5. The corpus sweep

At `11b7534b` there are **190** `EXACTLY` tokens in tracked `.l4` files (comments included), in:
`jl4/examples/ok` 18 files, `not-ok` 12, `legal` 6, `doc/tutorials/obligations` 3,
`doc/reference/regulative` 3, and one file each in `paper/case-studies/charities-jersey-2014`,
`jl4/experiments`, `jl4/examples/lsp`, `docassemble`, `blawx`, `doc/courses/advanced`,
`doc/concepts/legal-modeling`. **None in `jl4/examples/canon/`**, the vendored mirror, which must
not be edited here (CLAUDE.md §3.1; `etc/sync-canon.mjs --check` would refuse the PR). 25 markdown
pages outside `specs/` mention the keyword.

1. **Drop `EXACTLY` at every use** in deontic actions (and in `CONSIDER` iff R6 extends), keeping
   parentheses around expression operands. Meaning-preserving by R3, and the sweep proves it: for
   every file with a `#TRACE` or `#EVAL`, `l4 run` output before and after the edit, both under
   the **new** binary, must be identical apart from the deprecation warning. One exception is
   kept: `not-ok/tc/every-unbound-variable.l4` keeps its `EXACTLY` because its purpose is the
   unbound-operand error; its golden gains the deprecation warning.

   **CORRECTED 2026-09-16 (Phase E review, Phase F build), twice.** (a) Three more files keep the
   keyword, because a deprecated construct still needs fixtures: `ok/regulative-exactly-later-argument.l4`
   was swept and thereby lost its own subject (it is the `PatApp1` later-argument scope regression),
   so it is restored to the keyword and gains bare twins at its foot; it is now also where the
   warning's _pasteable_ branch is pinned, which nothing covered. `ok/regulative-exactly-constructor-overload.l4`
   and `not-ok/tc/action-pinned-function.l4` are new and keep it deliberately. (b) The sweep dropped
   the keyword but left the parentheses that had bracketed it, so 94 argument slots across 26 files
   read `Sign (t)` where R3 asks for `Sign t` — cosmetic in the corpus, not cosmetic in the pages
   that quote it (`doc/reference/regulative/EVERY.md` showed `Sign t` against an `every-example.l4`
   that said `Sign (t)`) and not cosmetic in the goldens, where the parens were the diagnostic's
   anchor (`every-cast-not-party` pointed at `(s)`, columns 28-31, while quoting `s`). Stripped, with
   a per-file `l4 run` differential over all 26 showing the Result blocks unchanged and only
   diagnostic ranges moving.

2. **The 34 hazard sites** (Appendix A.3) change meaning without changing text — that is the fix.
   Where a trace exists, add one mismatching event so the golden witnesses the narrowing:
   at minimum `doc/reference/regulative/deontic-example.l4` (§2's example) and the moved `EVERY`
   fixture. `jl4/examples/legal/ceo-performance-award.l4` is under a goldened glob and its
   residuals will re-print; the diff must be read and explained, not blessed blind.
3. **Docs.** Every page in the 25 that teaches `EXACTLY` is rewritten to teach the rule — in the
   reader's world (CLAUDE.md §6): "a name in an action refers to the thing it names; a new name
   is a placeholder that matches anything" — with one deprecation note in
   `doc/reference/regulative/DEONTIC.md` and `README.md`. The stale README paragraph "Order
   EXACTLY arguments before pattern names … currently rejected at evaluation time" (memo §1.4) goes.
   `doc/reference/regulative/EVERY.md:220-228` (the retired error) goes. `doc/reference/GLOSSARY.md`
   entry updated. `doc/test-docs.sh` must pass with **this branch's** `l4` first on `PATH`
   (CLAUDE.md §3.1, the stale `~/.local/bin/l4` trap).
4. **The skill.** `skills/writing-l4-rules/` (`SKILL.md`, `references/regulative.md`,
   `source-patterns/05-…`, `06-…`) corrected here. The `legalese/l4-plugin` copy is generated:
   after merge, port it by re-running `etc/build-plugin-bundle.mjs` (CLAUDE.md §1.0).
5. **Checker comments.** `TypeCheck.hs:1966-1975` and `:2186-2212` describe the old world; rewrite
   them to describe R1.
6. **Goldens.** After the sweep, one blessing pass: run `cabal test jl4-test`, read every changed
   `.actual` against its golden and classify the diff (warning removed; residual re-printed; error
   retired; new fixture; new trace), then bless by deleting only those goldens and running the
   suite twice (`failFirstTime`; **there is no `--accept` flag**). `etc/check-corpus-goldens.mjs`
   clean. `grep -c /Users/` over every new golden is zero (CLAUDE.md §3.1.1).

---

## 6. The printer

`L4.Print.prettyLayout` today prints a `PatExpr` as `(EXACTLY e)` (memo §2.3: the
`ceo-performance-award` residuals print `(EXACTLY Milestone Type)`). Under R3 that would print a
deprecated form. Change: a `PatExpr (Var n)` prints as `n`; a `PatExpr` of a literal prints the
literal; any other `PatExpr e` prints as `(e)`. Re-parsing the printed module under R1/R2 yields
the same resolved pattern because scope is the same module. The round-trip property in
`jl4/tests/Main.hs` (parse → print → parse → type-check) covers the first two; **the evaluation
differential of CLAUDE.md §3.2.1 is owed by hand** because `L4/Print.hs` is in the diff, with the
binary snapshotted first. `Rules.ExactPrint` is untouched (tokens).

**CORRECTED 2026-09-16 (Phase E review, Phase F build): "a `PatExpr (Var n)` prints as `n`" is
unsound for one name, and the sentence about round-tripping above was the confident version of the
same mistake.** Where `n` names a data constructor as well as a value, the printed bare name
re-parses under R1 row 1 as the **constructor pattern**, which is not what the pinned expression
meant — measured on `ok/regulative-exactly-constructor-overload.l4`, where `paint (EXACTLY red)`
printed as `paint red` and the residual changed which colour discharged the obligation. The printer
has no scope and cannot test for the overload, so it uses provenance instead: a pinned pattern
whose **source wrote the keyword** prints the keyword back (`exactlyKeywordRange`, moved to
`L4.Syntax` so the printer and the checker read it the same way), and one the checker **synthesised
for a bare name** prints bare — which is sound by construction, because R1 only synthesises for a
name it has already resolved to a non-constructor. After the sweep the second kind is almost all of
them, so residuals still print in the new spelling, which is what this section wanted.

**The differential was run twice, and the first run was measuring a stale instrument** — the
familiar §3.2.1 shape in a new place. `cabal build all` does **not** build test suites, so
`cabal list-bin jl4-test` handed back the phase-D binary and the printed modules came from the old
printer; `cmp` against the earlier snapshot showed the two byte-identical. Rebuild with
`--enable-tests` before snapshotting. Second run, 393 modules printed, 235 comparable: **230
identical, 5 differing**, all five accounted for and none of them this branch's — `ok/excel-date/serials.l4`
and `ok/ledger/bitemporal-recall.l4` stamp wall-clock time (§3.2.1 names both), `ok/mixfix-garden-path.l4`
is the loud failure §3.2.2 documents, and `legal/sg-succession/sg-wills.l4` with its
`canon/` mirror differ by a recursion-depth overflow in the printed module that **reproduces at
base**, on `l4-base` with a base-printed module.

---

## 7. Other consumers of `PatExpr`

Fourteen modules mention `PatExpr` at this base: `Catala/Lower`, `Dmn/Analysis`,
`EvaluateLazy/Machine`, `Export/Document`, `Parser/ResolveAnnotation`, `TypeCheck/Annotation`,
`Viz/GuardedRows`, `Desugar`, `Print`, `Parser`, `Nlg`, `Syntax`, `StateGraph`, `TypeCheck`.
While R6 keeps R1 and R3 deontic-only, R2 admits a bracketed expression in a `WHEN` without
`EXACTLY`, and it builds the same `PatExpr` that `EXACTLY` does there. So the `CONSIDER`-side
consumers (Catala, DMN, GuardedRows, Nlg) see no new kind of value, only a second spelling of one
they already receive. `StateGraph` and `Export/Document` read
regulative patterns and must be checked. Phase A inventories each consumer's handling; the build
lists any whose output changes and why.

---

## 8. The LSP

The "which reading did the machine take" signal leaves the text. Its home is hover: on a pattern
name, "refers to `price`, GIVEN at line 57" or "binds a new name". Semantic tokens distinguishing
binder from reference are the durable version and are **not** in this PR (smucclaw#954 notes no
LSP golden covers a regulative rule at all); hover is a SHOULD if it is cheap in
`jl4-lsp/src/LSP/L4/Rules.hs`, otherwise deferred to §10.

---

## 9. Acceptance

- `etc/verify-branch.sh <absolute path of the worktree>` green (full, not
  `--quick`), and the script's own "not run" list stated in the PR.
- New fixtures under `jl4/examples/ok/regulative/` (or beside their siblings): R1 lexical
  reference for each binder kind; R1 top-level and imported reference with the R5 notice in the
  golden; R1 selector-spelled wildcard unchanged; R2 each acceptance case; R7 type mismatch under
  `not-ok/tc/`; the moved `EVERY` fixture. Each `ok/` fixture carries a trace with one matching
  and one mismatching event.
- Deprecation warnings over the swept corpus: exactly the kept `not-ok` fixture. R5 notices:
  counted and reported.
- Evaluation differential (§6) run and reported: files compared, files differing, each difference
  explained.
- `doc/test-docs.sh` green with the branch binary first on `PATH`.
- `R6` decided by the criterion, with the `CONSIDER` numbers recorded in Appendix A.5.
- This spec's status header updated to BUILT with the commit, and Appendix A replaced by the
  base-`11b7534b` measurements.

---

## 10. Open, for Meng

1. **Keyword removal.** **DEFERRED 2026-09-30 (Meng):** the removal does not happen on 2026-10-01. It
   waits until the retiring-`EXACTLY` feature lands on `main` as its own synthetic PR, in the per-feature
   re-carve of main..unstable. Until then, measured at
   `f9a504b77` on 2026-09-30:

   - the keyword is still lexed (`jl4-core/src/L4/Lexer.hs:289`) and parsed;
   - `EXACTLY` in a deontic action keeps its deprecation warning, and `EXACTLY` in `CONSIDER` still draws
     none (the warning is gated to actions);
   - the `CONSIDER` guard spelling `WHEN <pattern> PROVIDED <cond>` (§4 R6) still awaits Meng's
     confirmation;
   - `git grep -o -w EXACTLY -- '*.l4'` gives 81 tokens in 26 files. 4 of those files are in the canon
     mirror, where every match is the English word in a comment (e.g. "reaches EXACTLY what this corpus
     computes"); those can change only in canon.

   The ruling it defers: RULED 2026-09-16 (Meng): _"sunset date for EXACTLY: 1 Oct"_ — removed on
   **2026-10-01**, everywhere (see §4 R6, RULED the same day). Counts at the ruling, `git grep -w EXACTLY`
   over tracked `.l4`: l4-ide `unstable` before #407: 205 tokens / 51 files (149 on code lines); after #407:
   47 / 17 (10 on code lines — 8 in fixtures whose purpose is the deprecation warning, 2 in `CONSIDER`);
   canon `main` 0; canon `mengwong/drafts` 7, all English prose in comments. `.md` outside `specs/`: 196 → 42.

   **Re-measured 2026-09-23, from `lts/draw-what-it-means`: the figures above are right and they are
   not the state the sweep will meet.** Both reproduce exactly — `git grep -o -w EXACTLY <ref> -- '*.l4'`
   gives 205/51 at the base `5f132c8ce` and 47/17 at #407's own tip `29819243e`. The merge
   commit `cb07560d9` is already **62 / 19**, because work that landed on `unstable` alongside #407
   carried the keyword, and `origin/unstable` today is **86 tokens / 26 files**. Seven files newly
   carry it in the week since the ruling; six of the seven are LTS-track commits
   (`doc/reference/regulative/lts-list-example.l4`, the four `etc/lts-reader-proxy/*/probes.l4`,
   `jl4/examples/bpmn/option.l4`) and the seventh is `jl4/examples/legal/miles-card/citi-rewards.l4`,
   and `jl4/examples/bpmn/tenancy.l4` gained three more without being new. Nothing counts it: the
   diagnostic is `SWarn`, so `l4 check` exits 0 and no gate reads it. **This branch swept
   `jl4/examples/bpmn/tenancy.l4` on 2026-09-23 (10 tokens, the file's whole holding), leaving the
   branch at 81 / 26** — done there because that file is the source of a §7.3 reader packet and of
   the `receipts` review plate, not to pre-empt this sweep. The removal PR is owed a check that
   `git grep -w EXACTLY -- '*.l4'` comes back empty and stays empty; without one, the next retirement
   regrows the same way.

2. **R5 severity.** RULED 2026-09-16 (Meng): stays **Info**; the diagnostic must say what to do. Wording,
   Meng's words verbatim (his verdict on the built text: _"is inscrutable"_; "free-variable pattern match"
   considered and withdrawn as non-standard — a pattern variable is the binding occurrence, the opposite of
   free; "placeholder variable" chosen for the first-time reader):

   ```
   In this action, `theLandlord` refers to
     theLandlord (defined at line 18)
   If you wanted a placeholder variable that matches any value, choose a name not already taken.
   ```

   An ERROR here was considered and rejected: it would forbid naming a top-level value in an action
   without a marker, and the marker is what R3 retires. **No notice at the action head** (Meng: _"i don't
   think we need to touch the action head"_; the head has a declared expected type, so an accidental capture
   is a type mismatch, and the 11 head references are parametric action values). _Earlier text:_ The count is now known — **19** notices over the swept corpus by the
   golden-text measure (§4 R5), or 59 by the broader whole-corpus `l4 check` measure that also
   reaches the two non-goldened `jerseyCharities2` files (§4 R5, "Phase D's raw count"). Meng's to
   set (`SInfo` today); nothing in the build depends on which way this goes.

3. **R5 field opening** — as built (legalese/l4-ide#403, `IMPLICIT-PROPS-DESIGN.md` §11.7.1), nothing inside a
   regulative, `EVENT` or inert body opens, so this interaction has **no live case** until opening is extended
   into regulatives, which is one of that PR's own owed rulings. _Original note:_ (`IMPLICIT-PROPS-DESIGN.md`
   §11.7, in build on `lang/r5-field-opening`).
   An opened field spelled like the action's own slot — `amount` in `Pay t landlord amount` inside
   a rule that opens a record with an `amount` — would flip from wildcard to reference under R1 if
   opened fields are lexical locals. Rule when R5 lands; this spec takes no position.
4. **Semantic tokens** for binder vs reference (§8). Hover was not added either (checked: the only
   LSP change on this branch, `jl4-lsp/src/LSP/L4/Rules.hs`, is the `Deprecated` tag on
   `DeprecatedExactly`, R3's own diagnostic — nothing about which reading R1 took). Still open.

**Settled by the build, and removed from this list rather than left to look open:** R6 fallout —
"only if the `CONSIDER` measurement finds a deliberate shadowing site" (the condition this item was
conditioned on). The measurement (Appendix A.5) found none: all 22 colliding `CONSIDER` binders are
deliberate wildcards (§4 R6), so the criterion applied cleanly and decided DEONTIC-ONLY with nothing
left over for Meng to rule on.

---

## Appendix A. Measurements (re-taken at `11b7534b`, superseding the `95dcd92d` memo)

Method: `etc/survey-pattern-binders.py --mode deontic`, now committed under `etc/` (the memo's own
`exactly_survey.py`, ported and hardened per the tool's own docstring). Unlike the memo, it does
**not** prefilter files by a `MUST`/`MAY`/`SHANT`/`DO` grep — a multi-clause `DECIDE` that desugars
to a regulative pattern carries no such literal token — so it walks `l4 ast` over every one of the
**1066** tracked `.l4` files (`git ls-files '*.l4'`), against the base binary (`l4-base`, `11b7534b`;
no code changes on top of it at this base), with the scope model in the tool's own module docstring:
module top level (`MEANS`/`ASSUME`/`DECLARE` and selectors, including nested `SECTION`s and one
level of `IMPORT`), section `GIVEN`s, a rule's own `GIVEN`/app-form params, `WHERE`/`LET` locals,
lambda params, `CONSIDER`/`EVERY` binders, and an outer action's own binders for `PROVIDED`/`HENCE`.

**53** of the 1066 did not yield a survey record — the full list is in the tool's own JSON output
(`files_failed`). They are not all the same kind of failure: **25** are the survey script's own
regex-based re-parse of `l4 ast`'s dump choking on a construct it does not handle (multi-line
strings and a few bracket forms — `PARSE FAIL` in the tool's stderr, one line per file, confirmed by
count); the remaining **28** are `l4 ast` itself returning nothing usable — deliberate `not-ok`/
parse-error fixtures, layout fixtures, and files with a third-party import the survey does not
resolve (`llm.l4` and its two importers). Three further files carry a one-level unresolved import
the survey notes but does not fail on: `llm` (`jl4/examples/advanced/legislative-ingestion.l4`,
`jl4/examples/ok/ai-simple.l4`) and `jerseyCharities2` (`jl4/experiments/jerseyCharities2-tests.l4`).

### A.1 Headline

| measure                                                                      |       count |
| ---------------------------------------------------------------------------- | ----------: |
| deontic action patterns (all modals)                                         |         757 |
| — with ≥1 argument                                                           |         229 |
| head is a constructor                                                        |         706 |
| head is `EXACTLY` (whole action)                                             |          35 |
| head is a bare name referencing a GIVEN / top-level (the `34a7c1c5` path)    |      4 / 11 |
| head is a bare-name wildcard binder (matches nothing in scope)               |           1 |
| argument-position bare-name binders                                          |          85 |
| argument-position `EXACTLY` references                                       |         114 |
| — of which `EXACTLY <name in scope>` / `EXACTLY (expr)` / the not-ok fixture | 107 / 6 / 1 |
| binders colliding with an in-scope term                                      |          62 |
| — with a field selector only (deliberate wildcards)                          |          26 |
| — with a local or module name (the hazard)                                   |          36 |
| binders colliding with an **imported** name                                  |           0 |

Every one of these is +2 (patterns, args, binders, collisions, hazard) or unchanged from the memo's
`95dcd92d` numbers, and the entire delta traces to one file,
`jl4/examples/canon/sg/child-support/sg-childcare-leave.l4`, vendored into the tree by PR #398
("canon-vendor", merged as `11b7534b`) after the memo ran. See A.3.
_Note 2026-12-02: that file left l4-ide's mirror that day; it is at `legalese/commons@ba32c99b8`, `subjects/sg/child-support/encodings/legalese/sg-childcare-leave.l4`, byte-identical to the mirror's copy at pin `2ae4fee7d` (`CANON-REGRESSION-CORPUS-SPEC.md` §4.3)._

### A.2 The 36, by innermost colliding scope

GIVEN 18 · WHERE local 6 · top-level MEANS/DECIDE 6 · outer action binder 4 · CONSIDER binder 1 ·
EVERY variable 1. Of these, 35 are the hazard (the file makes the reference intent plain), 0 are
deliberate shadowing, 1 is the `EVERY` error's own negative fixture. (Memo: GIVEN 17, outer action
binder 3, 34 total — both buckets gain exactly the one new file's two sites; see A.3.)

### A.3 The hazard sites

`doc/reference/regulative/deontic-example.l4` :61 :80 :279 :290 (`price`, `price`,
`expressPrice`, `price`); `doc/courses/advanced/module-a1-regulatory-examples.l4:196` (`matter`);
`module-a2-cross-cutting-examples.l4` :174 :202 :253 :258 :281 :285 :370 :376 (`violation`,
`notice`, `decision` ×4, `amount`, `the late amount`); `module-a3-contracts-examples.l4` :234 :331
:335 (`amount`, `m`, `m`); `jl4/examples/legal/ceo-performance-award.l4:391` (`Milestone Type`,
WHERE local; **goldened**); `jl4/experiments/promissory-note-amount.l4` :84 :97 :105
(`The Lender`, top-level); `safe-post-new.l4` :343 ×2 :398 ×2 :430 ×2 (`conversion shares`,
`share class`, `investor entitlement`, `the Purchase Amount Currency`, `Cash-Out Amount`);
`patterns_and_idioms.l4` :157 :170 ×2 :182 :191 :593 ×2 (`amount`, `goods`, `buyer`,
`serviceType`, `provider`, `loanAmount`, `lender`); `not-ok/tc/every-rebinds-variable.l4:13`
(`t`, the fixture).

**NEW since the memo** (landed by PR #398's canon vendoring, present only at `11b7534b`):
`jl4/examples/canon/sg/child-support/sg-childcare-leave.l4` :259 :262 (`days` colliding with its
rule's own `GIVEN`; `days` again, this time colliding with an outer action's own binder as well as
the `GIVEN`). Both read, on inspection, as the same hazard as the other 34 — the file's own drafter
plainly meant the `GIVEN` value, not a fresh wildcard.
_Note 2026-12-02: `sg-childcare-leave.l4` left l4-ide's mirror that day; at `legalese/commons@ba32c99b8` its lines 259 and 262 are the two sites named above (`MUST (`grant the leave` days)` and `MUST (`take the leave` days)`)._

### A.4 The 26 selector-spelled wildcards

Unchanged in both count and membership at `11b7534b` (checked against the full `selector_sites`
list, not just the count). Every one read is a deliberate wildcard named after the slot, usually
refined by `PROVIDED`: `Pay Alice \`Ms Ng\` amount` (`doc/tutorials/obligations/several-parties.l4:201`),
`Deliver (EXACTLY theLandlord) what`and`Pay (EXACTLY t) (EXACTLY theLandlord) amount`
(`doc/reference/regulative/every-example.l4:23,40,63`), `ok/every/\*.l4`, `maintain eligible
service status Service Status PROVIDED …`, `Convert SAFE issue PROVIDED issue EQUALS …`.

### A.5 `CONSIDER` binders (Phase A1, base `11b7534b`, measured 2026-09-16, tool committed as `1b0b5bfe`, 2026-09-16)

Tool: `etc/survey-pattern-binders.py`, `--mode consider`, over the same 1066 tracked `.l4` files
(the same 53 files fail to yield a record, for the same two reasons as A.1 — confirmed identical
file lists between the two modes' runs).

| measure                                                      |                  count |
| ------------------------------------------------------------ | ---------------------: |
| `CONSIDER` nodes (literal + desugared multi-clause `DECIDE`) |                    993 |
| branches (`WHEN` + `OTHERWISE`)                              |                   2303 |
| branch bare-name binders                                     |                   1094 |
| binders colliding with an in-scope term                      |                     57 |
| — selector-only                                              |                     35 |
| — local-or-module (the candidates for R1)                    |                     22 |
| — of those, from a desugared multi-clause `DECIDE`           |                      0 |
| by innermost non-selector collision bucket                   | `GIVEN` 18, `import` 4 |

All 22 are deliberate wildcards; see §4 R6 for the reading of each and the decision.

### A.6 Literals and expressions in pattern position

Re-measured 2026-09-16 on **this branch's own binary** (`41809c4d`, copied from the phase-F snapshot
`l4-fix2`/`jl4-test-fix2`; not the `lang/r5-field-opening` binary the first
measurement used). Probe `lit3.l4`: `MUST pay 100` pending on `pay 1`, `FULFILLED` on `pay 100`;
`CONSIDER 5 WHEN 3` → `"other"`, `CONSIDER 3 WHEN 3` → `"three"` — unchanged from the earlier probe,
as expected (R1/R2 do not touch literal patterns).

The arithmetic case changed, because R2 is what makes it change: probe `r2.l4`'s
`MUST pay (price PLUS 50)` (`GIVEN price IS A NUMBER`) now **type-checks** (`Check succeeded`,
where the pre-R2 binary gave the parser error `unexpected PLUS`) and evaluates correctly —
`PARTY Tenant DOES pay 150` fulfils it when `price = 100`, `PARTY Tenant DOES pay 100` leaves it
pending. The other three R2 acceptance-case probes in the same file check and run as R2 specifies:
`MUST payM (Money 1000 "USD")` (already a constructor pattern) is unaffected;
`MUST Receipt landlord t (amount MINUS 5)` resolves the same way as the `pay` case;
`MUST Deliver (p's landlord) what` checks clean.

### A.7 The cost of trying the pattern reading first (MATRYOSHKA, measured 2026-10-07)

Trying a bracket as a pattern and then as an expression compounds.
When the bracket holds a `CONSIDER` or a `MUST` whose own pattern slot holds the next bracket, the failed pattern attempt has already parsed the inner bracket, and the expression reading parses it again.
Probe: `CONSIDER 3 WHEN G THEN 1, OTHERWISE 2`, where each level of `G` is `((CONSIDER 1 WHEN G' THEN 1, OTHERWISE 2) PLUS 1)`.
`l4 check` on `fix/parser-nested-parens` at `7f3cb6c34` took 0.50 / 1.55 / 6.03 s at depth 8 / 10 / 12, and the same nest after `MUST pay` took 0.40 / 2.00 / 5.93 s.
On `unstable` at `21467cd84`, where the bracketed-expression doubling fixed by that branch also applied, the first probe took 0.14 / 0.84 / 6.20 s at depth 4 / 6 / 8.
These are single runs on a loaded machine, kept as the record of what prompted the work; no binary of `7f3cb6c34` survives to re-run them.

**What the parser does now.**
Both readings go through `memoGroup` (`jl4-core/src/L4/Parser.hs`), which parses a bracketed expression, and a bracketed pattern, at most once at each position (for each value of `ofIsAnchor`) in one run of the parser.
The first parse of a group runs to completion and its whole outcome is recorded: the state it left, whether it consumed input, and its value and hints, or its error.
A second parse at the same position replays that outcome.
The memo sits below megaparsec in the parser's monad stack, so a group parsed inside an alternative that then fails stays parsed.
`parenPatternOrExpr` is otherwise as it was on `unstable`: the same two readings in the same order, with megaparsec merging their errors as it always did.
So the memo cannot change a parse or a parse error, by construction, not only on the cases measured below.
The branch's two earlier commits are a different case: `e98519803` (a bracketed expression and its genitive projection) and `939e94bac` (the operand after a mixfix keyword) rewrite code that produces errors without a memo.
They match `unstable` by the arguments in their comments and by the measurements below, not by construction.
The comment at `memoGroup` gives the argument: the outcome of parsing a group depends only on its position and on `ofIsAnchor`, the one `Env` field any parser changes, and the annotations and delayed errors a group adds are only ever added at the front and never read while parsing, so they can be replayed.
A later change that broke one of the four invariants listed there would fail silently: the memo would replay a wrong tree or a wrong error, with exit code 0 and no other test failing.
So they are now checked, on the inputs the tests give, by parsing with the memo on and off (`execProgramParserWithHintPassUnmemoised`) and requiring the same tree, hints and warnings, or the same errors: jl4-test's `parser memo changes nothing (memo on = memo off; #1017)` does it for every file the suite's other blocks read (569 at `0ef1ac6fb`), those that fail to parse included, and `memoSpec` in `NestedParenParserSpec` for broken and whole nests three or four deep, which the corpus has few of.
A scratch build that broke invariant 1 (the pattern reading rewrites the input ahead of it) or invariant 2 (a `local` empties the mixfix hints), or that made the memo drop the annotations or the pending errors collected before a group, failed `memoSpec` each time; the corpus test caught only the dropped annotations.

An earlier version of this fix (`ea2d71f67`) checked a group's pattern shape before reading it and recovered the pattern reading's error by re-reading the group.
Where two failing brackets nested, that changed the reported error.
Of the 46 stored fuzz cases where it differed from `21467cd84`, it reported an earlier token in 29, always a bracket or keyword that was not at fault (`EXACTLY` in 13, `FOLLOWED` in 9, `(` in 7), and in 2 of those that replaced an indentation diagnostic.
In the other 17 it reported the same token but left one keyword out of what it expected (`EXACTLY` in 15, `FOLLOWED` in 2).
The memo replaced it.

**Evidence that errors and parses are unchanged**, each compared with `l4 ast` against a build of `21467cd84`:

- every `.l4` file in the tree, 1204 of them (1175 parse, 29 do not): output byte-identical;
- 22,000 fresh fuzzed snippets with a bracket in pattern position, valid, broken and mixed: 0 differences;
- 2,222 edits of nine snippets (every typing prefix, with and without its brackets closed, and every single-token deletion and insertion): 0 differences, where the shape-check version differed on 28;
- the 46 stored fuzz cases and 6 hand-written nests on which the shape-check version differed: all now identical.

`NestedParenParserSpec` pins six of those errors, each copied from the `21467cd84` build.
Compiled against the shape-check version's parser, those six fail; compiled against `21467cd84`'s, they pass.

**Cost.**
`l4 format`, CPU (user + sys), best of 3, with the three builds interleaved in one run on a machine under heavy load from other work.
Times under about 0.05 s are mostly process start-up.

| shape (in a `WHEN`)                                                                                 | depth            | this branch                   | shape check (`badea173a`)     | `21467cd84`                   |
| --------------------------------------------------------------------------------------------------- | ---------------- | ----------------------------- | ----------------------------- | ----------------------------- |
| the valid probe above                                                                               | 8 / 40 / 80      | 0.026 / 0.066 / 0.114         | 0.038 / 0.111 / 0.179         | 9.09 / over 60 s wall         |
| broken chain: each level `(f (CONSIDER 1 WHEN G THEN 1, OTHERWISE 2) x PLUS)`, `(1 PLUS)` innermost | 8 / 16 / 32 / 64 | 0.027 / 0.044 / 0.042 / 0.068 | 0.041 / 0.172 / 0.585 / 2.642 | 0.416 / over 60 s wall        |
| broken, alternating: each level `(f (g (CONSIDER …) b PLUS) a PLUS)`                                | 8 / 16 / 32 / 64 | 0.025 / 0.032 / 0.051 / 0.072 | 0.068 / 0.218 / 0.784 / 3.512 | 9.03 / over 60 s wall         |
| unclosed: `((CONSIDER 1 WHEN ((CONSIDER 1 WHEN …` and no bracket closed                             | 6 / 8 / 10 / 12  | 0.029 / 0.020 / 0.021 / 0.034 | 0.095 / 0.339 / 1.223 / 5.264 | 0.733 / 6.47 / over 60 s wall |

The parser now reads every shape in the table in time linear in depth, but `l4 format` and `l4 check` on the valid probe grow faster than that above a few hundred levels.
At depth 256 / 512 / 1024 this branch takes 0.195 / 0.314 / 0.627 s on the broken chain, 0.232 / 0.466 / 0.903 s on the alternating one and 0.120 / 0.225 / 0.424 s on the unclosed nest, which is linear.
On the valid probe it takes 0.293 / 0.608 / 1.545 s, which is not.
GHC's count of bytes allocated, which load cannot change, shows where the time goes.
With `#EVAL )` added after the valid probe, so that the whole nest is parsed and then the module fails to parse with nothing printed or checked, allocation doubles exactly with each doubling of depth: 0.71 / 1.42 / 2.82 / 5.64 GB at depth 256 / 512 / 1024 / 2048.
Without it, `l4 format` allocates 0.95 / 2.37 / 6.70 / 21.2 GB (×2.50, ×2.83, ×3.17 per doubling) and `l4 check` 1.47 / 3.86 / 11.4 / 37.8 GB (×2.63, ×2.97, ×3.31).
So the growth beyond linear is in work done after the parser has finished, in code this branch does not change.
For comparison, the shape-check version's parser alone allocated 2.44 / 7.19 / 23.7 GB at depth 256 / 512 / 1024 with the same `#EVAL )` (×2.95, ×3.30).
On the shape-check version, broken nests that took its re-reading path grew about fourfold per doubling of depth from 16 to 64 (quadratic), and an unclosed nest still doubled with every level, as the table shows.
On the six largest files in the tree (3,600 to 6,200 lines), `l4 format` is no slower than either build: 1.12 s against 1.37 s (shape check) and 1.56 s (`21467cd84`) on the largest.
Where nothing is read twice, the memo costs a little.
On a broken expression nest outside pattern position, `#EVAL ((1 PLUS) PLUS)` 4096 / 8192 deep, this branch took 0.39 / 0.78 s against 0.26 / 0.58 s for the shape-check version, and on `#EVAL ((((1` with 8192 / 16384 brackets and none closed, 0.56 / 1.07 s against 0.48 / 0.91 s (best of 3, interleaved, in a later run than the table).
Both grow linearly on both builds, and allocation is within 2% of the shape-check version's.
The memo keeps every group's outcome until the parse ends, and the peak heap is larger: 110 MB against 63 MB on the first nest at depth 8192.
The annotations and delayed errors collected inside a group are joined to the enclosing ones with `added <> outer`, and on deep nests heavy with annotations that costs more than the shape-check version: with 16 inline NLG annotations per level, review measured 5.53 against 4.54 GB allocated at depth 1024, and 54.5 against 32.6 GB at depth 4096, which were not re-measured for this section.

**Not fixed here.**

- `l4 format` and `l4 check` on a valid nest more than a few hundred levels deep: the work after parsing grows faster than linearly, as measured above.
  The parser is not the cause, and this branch does not change the code that is.
- A nest of brackets that are patterns, such as `(node (node … leaf))` or `(f (f … (x PLUS 1)))` in a `WHEN`, is parsed in time that grows faster than linearly, on all three builds.
  With `#EVAL )` after the nest, allocation at depth 256 / 512 / 1024 / 2048 grows ×2.46 / ×2.83 / ×3.20 per doubling on this branch (2.13 GB at depth 2048), ×2.59 / ×2.96 / ×3.31 on `21467cd84` (4.04 GB) and ×3.35 / ×3.63 / ×3.80 on the shape-check version (27.0 GB).
  This predates the branch.
- A `LET`'s relaxed one-binding reading (`singleInlineLetDeclRelaxed`): when a second binding follows the first instead of `IN`, the whole binding is read again.
  Nested through right-hand sides that are not bracketed, that doubles with every level: 0.24 / 0.86 / 3.5 s at depth 8 / 10 / 12 (one run each), the same on all three builds.
  When the right-hand sides are bracketed, the memo covers it: 0.02 to 0.04 s at depth 4 to 12, against 4.96 s at depth 12 for the shape-check version.
- Type checking a deep nest that is badly typed: `l4 check` on `((PARTY alice MUST pay … WITHIN 3) PLUS 1)` nested 8 deep takes 5.1 s on this branch and 4.8 s on the shape-check version, where `l4 format` on the same file takes 0.064 s.
  That time is spent after parsing, and `21467cd84` takes 16.6 s.

---

---

## Appendix M. Measurements on `main` (2026-12-12)

Everything above this appendix is `unstable`'s measurement.
These are `main`'s, taken on `main` at bf268022ee and on the tree with this change.
The survey, the `l4 run` comparison and the timing were taken when `main` was at d908c38587, which differs from bf268022ee in no file under `jl4/`, `jl4-core/`, `jl4-lsp/`, `jl4-service/`, `doc/`, `specs/` or `ts-shared/` (`git diff --stat d908c38587 bf268022ee` over those paths is empty), so they hold for it; they were not taken again.
The counts in M.1 were taken again at bf268022ee, and are the same.

### M.1 The keyword in the corpus

`git grep -w EXACTLY -- '*.l4'` on `main` at bf268022ee finds 48 tokens in 9 files: 36 in code and 12 in comments.
Of the 36 in code, 23 are in the actions of deontic rules, 12 are in the clauses of `ok/pattern-matching-literal-clauses.l4`, and 1 is in a `CONSIDER` (`ok/contracts.l4`).
With this change it finds 41 tokens in 6 files: 21 in code and 20 in comments.
Of the 21 in code, 8 are in deontic actions and each draws the deprecation warning (7 in `ok/regulative-exactly-later-argument.l4`, which keeps them to test the evaluator change, and 1 in `not-ok/tc/action-pinned-function.l4`), and the other 13 are the same 12 clauses and 1 `CONSIDER`, which R6 leaves alone.
Every other deontic action of `main`'s own corpus lost its keyword.

### M.2 Colliding names, before the change

The survey of Appendix A, adapted to the shape of `main`'s syntax tree (the script is not committed), read 849 of the 851 tracked `.l4` files; 55 of them gave no syntax tree.
It found 270 deontic actions, 69 bare names in argument position and 21 `EXACTLY` in argument position.
Of the 69 bare names, 38 collide with an in-scope term.
Ten collide only with a field selector, and stay fresh names.
Twenty-eight collide with something that now makes them a reference: 14 with a `GIVEN`, 5 with a `WHERE` local, 2 with an outer action's name, 1 with a `CONSIDER` variable and 6 with a top-level name.
They are in `doc/courses/advanced` (module A1 1, A2 6, A3 3), `doc/tutorials/getting-started/loan-rules-example.l4` (1), `jl4/examples/legal/ceo-performance-award.l4` (1) and `jl4/experiments` (16, in three files).

`l4 run` over all 851 tracked files, with a binary built from `main` and with one built from this change before the sweep, compared `#EVAL` and `#TRACE` results.
In 839 files they are identical, or there are none.
In 8 files the result is a residual obligation that prints differently: an action prints on one line, and a pinned expression keeps its brackets.
In 1 file the result is a random identifier.
Six files in `jl4/experiments` stopped at a parse error before and parse now (R2): three of them run, one checks clean, and two stop at a type error.
No result in a file that ran before changed its verdict.
So `main`'s own corpus contains no trace whose verdict turned on the defect, and the defect is shown by the new fixtures, not by an old one.

### M.3 Notices and warnings, after the sweep

`l4 run` over all 863 tracked `.l4` files (the 851 of `main` and the 12 new fixtures), with a binary built from this change after the sweep, draws 35 `lint/action-pattern-reference` notices in 10 files and 8 `lint/deprecated-exactly` warnings in 2 files.
The 8 warnings are the deliberate ones, in `ok/regulative-exactly-later-argument.l4` and `not-ok/tc/action-pinned-function.l4`.
Of the 35 notices, 6 are in three fixtures that exist to draw them, 3 are in `legal/promissory-note.l4` (`The Lender`, a top-level definition used as a value), and 26 are in six files of `jl4/experiments`, which no golden glob covers.
The notice is Information, so none of these is a failure.

### M.4 The cost of trying the pattern reading first

`l4 check` over the 234 `.l4` files of `jl4/examples/ok` on `main` (the same files at d908c38587 and at bf268022ee), copied outside the worktree so that both binaries read the same text, one process per file, five rounds alternating the two binaries, the first built from `main` at d908c38587 and the second from this change, both built with `cabal build`'s default optimisation (-O1).
Allocation, from `+RTS -s`: 55,595,137,000 bytes before and 55,816,625,624 after in the first round, which is 221.5 million bytes more, or 0.40%.
The same figure varies by about 12 thousand bytes from round to round, so the difference is not noise.
CPU time summed over the 234 files, per round: 13.90 to 14.80 s before (median 14.26 s) and 14.24 to 14.89 s after (median 14.71 s), which is 0.45 s more, or 3.2%, at the medians.
The host's one-minute load was between 5 and 10 during those rounds, so the timing is a bound and not a ratio; an earlier three-round run under a load of 10 to 45 gave 21 to 24 s per round for both and could not tell them apart, though its allocation agreed with this one.
The file with the largest increase, `ok/legal-persons-tests.l4`, allocates 9.1 million bytes more.
Depth is covered by `NestedParenParserSpec`, which nests a bracket 40 levels deep in each pattern position, and passes.
