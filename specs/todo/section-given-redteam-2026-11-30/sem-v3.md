# Red team `sem`, re-check of proposal version 3

Re-check of `specs/todo/SECTION-GIVEN-FACTORING-PROPOSAL.md` at commit `0f3631d8a`, 2026-11-30.
"Today" is the snapshot binary `redteam/l4-snapshot`, `JL4_LIBRARY_PATH` unset; probes are `redteam/sem/*.l4` (new ones for this re-check are `v1`, `v1q`, `v2`, `v3`, `v3e`, `v4`, `v5`, `v5lib`).
Every "under version 3" answer is my reading of a quoted rule; nothing is built.
Defaults assumed: B1-a, B7-a, and §3.2 as written.

## 1. Verdict

**SURVIVES**, on the narrow question.
None of my version 1 witnesses still produces a silent wrong answer under §3.2 and §3.3, and I could not construct a new silent one from needs passing up.
What remains is four places where version 3 is unspecified or contradicts itself, each loud or build-time, and one rule that refuses a program that works today.

## 2. Findings, most severe first

### v3-1 (serious; loud if ruled, silent if left to the implementer) — At a root the only address is a spelling, and version 3 rules only the directive `WITH`

§3.3: "At a root, a `WITH` that names a spelling held by two needs is refused".
§3.2 item 3 lists three kinds of root: "a directive, an `@export`, a request to the service".
Nothing says what an `@export` does when its rule has two needs with one spelling; a request row is a JSON object, so both needs would be one key.
Today this is refused at the export itself: `sem/v2.l4` (`@export default b`, where `b` needs `A.x` and `A.B.x`) gives `check/ambiguous-root-binders` on `l4 batch`, before any row is read.
Version 3 makes the case much easier to reach, because needs now cross `IMPORT` (§3.5): two libraries that each declare `GIVEN rate` meet in any importer's export, and the importer owns neither declaration.
Witness for the cross-module shape, today: `sem/v5.l4` imports `sem/v5lib.l4` (heading `rate`) and declares its own heading `rate`; a bare `rate` in the importer's rule is `check/ambiguous-identifier` between `Mine.rate` and `Rates.rate`.
There is also no qualified spelling to tell them apart at a root: `sem/v1q.l4`, ``#EVAL b WITH `A`.x IS 5``, is `check/not-a-function` today.
Repair: state that an `@export` whose needs hold two same-typed declarations under one spelling is refused (today's rule, kept); say that the pun or a `WITH` at the inner use (`` `lib fee` WITH rate ``) is the bridge; and rule whether an importer may read a library's heading input by bare name at all (B2 is silent across `IMPORT`; today the name leaks in, per v5).

### v3-2 (serious, loud) — The root refusal as worded rejects type-directed supply that works today

Same sentence of §3.3.
`sem/v4.l4`: one heading declares `foo IS A NUMBER` and `foo IS A BOOLEAN`; `both` reads both; `#EVAL both WITH foo IS TRUE, foo IS 4` answers `5` today, and `bar WITH foo IS 1` answers `3`.
That is the shape of `jl4/examples/ok/section-given-tdnr.l4`.
Today's refusal fires only when the two declarations cannot be told apart (`sem/v1.l4`, nested same-typed `x`: `check/ambiguous-root-binders`).
Under the quoted sentence both v4 directives name "a spelling held by two needs" and are refused.
Repair: "…held by two needs of the same type", or "that the value's type does not select between".

### v3-3 (serious, build-time) — §3.1 still says "before type checking"; §3.2 and §4 need the opposite, and what replaces Discharge is a post-body fixpoint plus a rewrite

§3.1: "It happens before type checking, and the result is the rule's type."
§4: "the needs of §3.2 are computed by the checker, over each recursive group".
A need depends on which rule a name resolved to (overloads, field opening by identity), so it cannot be known before checking.
The checker does not check rule bodies in dependency order: signatures are scanned first and bodies follow in file order (the comment at `TypeCheck.hs:6244-6253`; `stronglyConnComp` is used once in the file, at `:7281`, not for ordering rule bodies).
So at a use of a rule declared later in the file, that rule's needs are not yet known, and the fill (trailing arguments, or a lambda for a value use) cannot be written during that body's check.
The well-defined shape is: check all bodies with needs ignored (they do not affect unification, because a use has its result type whatever it needs); solve needs as a least fixpoint over the resolved module; then rewrite every use.
That is `readSets` and `rewriteExprs` of `Discharge.hs:139` and `:318-323`, run inside the checker and recorded in the interface.
It is sound, and it does remove the two-arity cause.
But bar item 1 ("`L4.Discharge`'s post-check pass ... deleted, not bypassed") should say which it means: the module as a separate evaluation-time pass goes; a post-body pass with the same fixpoint stays.
Two consequences to write down:
the need set must sit on the rule's type scheme beside its type, not inside `Fun`, or a 0-ary rule of type NUMBER with a need stops unifying with NUMBER;
and a library that adds one read of a heading input changes the type and export schema of every transitive caller in every importer, by design.

### v3-4 (serious, build-time) — #1119 still has no core form under "fills are positional"

§3.2: "`adder`'s need is filled at the use, and the result is applied to 5", and "a filled need is an ordinary positional argument, trailing the rule's own inputs".
`adder` has no inputs of its own, so `` `adder` 5 `` elaborates to `adder` applied to `5` and to a trailing `rate`.
The closure for `adder` takes one parameter (`rate`) and returns a function; two arguments against one parameter is exactly today's one-file failure in #1119, "given signatures' values' lengths do not match".
An application's head is a name (`Syntax.hs:316`) and `(adder 3) 5` does not parse (`sem/p26.l4`), so "apply the result" cannot be written in the core.
Repair: say that the evaluator applies `Filled` arguments to the rule first and the remaining arguments to its result (a static rule keyed on the mark, replacing `matchGivens'`'s guess), or elaborate to a minted `WHERE` local.
Either is small; neither is in the text, and #1119 is in bar item 2.

### v3-5 (minor, loud) — A directive's need that arises in an argument has no place to be supplied

§3.2 item 3: "At a root ... a need is supplied by `WITH`".
`WITH` belongs to one call, not to the directive.
In `#EVAL apply addl` (`sem/p16.l4`, today `19` from the default) the need for `limit` comes from the argument `addl`; `apply` itself needs nothing, so a `WITH limit IS 5` on `apply` is `check/unread-implicit-supply` (today, and §4 keeps that error), and `addl WITH limit IS 5` as a value is `check/missing-named-arguments` today (`sem/p24.l4`).
Version 3 does not say that a rule with inputs of its own may take a `WITH` naming only needs and remain a function.
Not a regression (today is the same); it is the natural explicit form of what §3.2 does implicitly and should be allowed.

### v3-6 (minor) — Residue

- **Field-opening rank is not pinned.** §3.2 says opening "resolves by identity"; it does not say whether a rule's own input's opened field still outranks a same-spelled heading input (`sem/p14.l4`, `50` today). Add p14 to §12 so that bar item 4 holds it.
- **`WITH` inside a rule naming a doubly-held spelling.** §3.3 refuses it "at a root"; the same refusal is needed at any call (`AmbiguousImplicitSupply` today, `TypeCheck.hs:340-342`), and for the pun.
- **Whose name is on the left of `WITH`.** With B2-a a caller outside the reach may supply a need it cannot name in a body (`k WITH limit IS 2` from another section, p17). Say that the left side is looked up among the callee's needs, not in the caller's scope; today's `isSectionBinderSupply` is per-module (`TypeCheck.hs:6193-6196`) and is why #1120 fails.
- **An untyped heading `GIVEN`** (`sem/p6.l4`) has a need whose type is solved by whichever body uses it; with the 0-ary placeholder gone (§4) the variable needs a home, and it must be solved before the interface is written.

## 3. My version 1 witnesses against version 3

| witness                            | version 3, my reading                                                                                            | status                                                 |
| ---------------------------------- | ---------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| sem-1, p19 nested `x`              | `b` needs `A.x` and `A.B.x`; each takes its own default at the root; `12`, with a B7-a warning                   | repaired                                               |
| sem-1, p19b siblings               | `#EVAL b` answers; `#EVAL b WITH x IS 5` refused, as today                                                       | repaired                                               |
| sem-2, p17 `usesK WITH limit IS 2` | `usesK` acquires the need; `4`                                                                                   | repaired                                               |
| sem-2, p1 `WITH dl IS 9`           | `100`                                                                                                            | repaired                                               |
| sem-2, the two `legal/` files      | card B2; under B2-a they move their `GIVEN`s, under B2-c unchanged                                               | open by design                                         |
| sem-3 twins (p14, p15, p21, p27)   | acknowledged in §8; bar item 3 lists fixtures with no twin                                                       | repaired, except the rank (v3-6)                       |
| sem-4 unread inputs                | not demanded; `usesC` = `6`, `` `double threshold` `` = `36`                                                     | repaired                                               |
| sem-5 keyword-only in `Fun`        | acknowledged, §3.1                                                                                               | open, build work; see v3-3 for where the need must sit |
| sem-5 position 1, positional call  | trailing argument with `Filled`, dropped by the printer                                                          | repaired                                               |
| sem-5 position 2, rule as value    | a lambda over its own inputs                                                                                     | repaired (the `Unique`-minting moves into the checker) |
| sem-5 position 3, `adder 5`        | still no core form                                                                                               | **stands**, v3-4                                       |
| sem-6 (p10, p12, p20)              | under B1-a no local, binder or opened field supplies a need; `130`, `LIST 31, 32`, `30`, `TRUE`, `TRUE` as today | repaired; returns in full under B1-c                   |
| sem-7 type fall-through            | a pun's mismatch is an error                                                                                     | repaired                                               |
| sem-8 roots                        | directives are roots; unsupplied is reported when needed                                                         | repaired                                               |
| sem-9 computed fields              | kept, a projection is a use                                                                                      | repaired                                               |
| sem-10 deletions                   | §4 lists what stays                                                                                              | repaired, subject to v3-3's reading of bar item 1      |

## 4. §12, the rows from my probes

Checked against my own runs.

- `sem/p17.l4`, `usesK WITH limit IS 2`: today `4`. Correct. Version 3 `4`: follows from §3.2 item 1.
- `sem/p17.l4`, `usesK` with nothing supplied: today "needed to know the value of `limit` but it is an assumed term". Correct.
- `sem/p1.l4`, `` `the mid reader` WITH dl IS 9 ``: today `100`. Correct.
- `sem/p19.l4`, `#EVAL b`: today `12`. Correct. The row should add that `#EVAL b WITH x IS 5` on the nested form is refused today too (`sem/v1.l4`).
- Missing rows worth adding: `sem/v4.l4` (`5` today; refused under §3.3 as worded, v3-2), `sem/v2.l4` (export refused today; unspecified, v3-1), `sem/p14.l4` (`50`).

## 5. Attacks on §3.2 that it survived

- **Mutual recursion.** The need equation `R(f) = reads(f) ∪ ⋃ (R(g) \ supplied)` is monotone, so the least fixpoint exists; `sem/p13.l4` (`even`/`odd`, `fact`) answers today by the same equation. A pun whose right side is the caller's own need reads it, so it cannot hide a need.
- **A rule used as a value whose need is acquired only at the use.** The need attaches to the rule containing the use, and the lambda closes over that rule's parameter (`sem/p16.l4`: `all adult ps`, `apply addl`, `apply getAdd` all answer today). A function-typed parameter cannot carry a need, and it does not have to. The only gap is v3-5.
- **Laziness.** Fills are arguments fixed at check time; a default is taken only at a root, as today's shared root thunk is. I found no order of forcing that changes which declaration's value a read sees.
- **Records and computed fields at the boundary.** `sem/v3e.l4`: a record returned from an export is emitted without its computed fields (`{"Person":[20]}`), so no need can arise at serialisation, outside any written use.
- **Diamond imports.** One declaration has one identity however many paths import it, so a need arriving twice is one need. Argued from the `Unique` carrying its module, not probed.
- **Not examined:** `EVERY … WHOSE`, as before; contracts beyond the argument in my first report.
