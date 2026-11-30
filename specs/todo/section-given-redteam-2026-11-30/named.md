# Red team, angle `named`: named-only calling (§3.5, fork F8)

Reviewer id `named`, 2026-11-30.
Proposal read: `specs/todo/SECTION-GIVEN-FACTORING-PROPOSAL.md` at `e9f22290b`, worktree `/Volumes/transcend/src/l4wt/section-given-factoring`.
Probes ran on the snapshot binary `scratchpad/redteam/l4-snapshot` with `JL4_LIBRARY_PATH` unset.
Probe files, counter scripts and `counts.json` are in `scratchpad/redteam/named/`.
The proposal is not built, so every statement of what it would do is my reading of its rules, and the sentence I read is quoted.

## 1. Verdict

**WEAKENS.**
The base proposal (layers 1 and 2, with F2's default that only section inputs are sinks) takes no damage from this angle.
§3.5 as written does not survive.
Function types carry no input names, so positional application cannot be withdrawn.
Mixfix calls are positional too, which §3.5 gets backwards.
Once every input can be filled, F8 forces the reopened reading of F1 (R2 reopened).
That combination makes two errors that are loud today into silent wrong answers: an omitted argument at a recursive call, and a rule passed as a value.

## 2. How I counted, and what the counter misses

- **Instrument.** `l4-snapshot ast FILE` (the parsed tree, before checking), with every `Anno` record stripped, parsed as Haskell `Show` output, then walked by `named/analyse.py`.
  The tree is parsed and not resolved, so the counter classifies each callee itself, using the file's own definitions, then the definitions of `jl4-core/libraries`, then every other file in the corpus.
- **Groups.** The brief named four groups: `jl4/examples/legal` (9 files), `jl4/examples/ok` (440), `jl4-core/libraries` (22) and `doc` (123).
  I also counted the canon mirror `jl4/examples/canon` (60 files, 67,541 lines), because the legal corpus has mostly moved there.
  Canon is shown separately throughout and is not added into the four.
- **Coverage.** 654 of 657 files were counted.
  Three were dropped because the dump prints string literals with unescaped inner quotes, which my parser cannot read: `canon/sg/child-support/sg-child-support-cases.l4`, `ok/datetime-text-zones.l4` and `ok/jsonencode-date-time.l4`.
  None of the 657 failed to parse in `l4`.
- **A positional call** is an `App` with at least one argument.
  In the parsed tree a variable is `App n []`, so a bare reference is not a call.
- **A mixfix call** parses as `App <first keyword> [arguments and later keywords]` (`named/mix.l4`, the `ast` dump).
  The counter subtracts the later keywords to get the real arity.
- **A pun** is an argument that is a bare name spelled exactly like the callee's input at that position.
  This is the case filling by name would reproduce with nothing written.
- **Misses.**
  - Overloads are matched by arity only.
  - Calls into an imported non-library file resolve through a corpus-wide table, which can pick a same-named definition in the wrong file.
    For rules passed as values I report only the same-file and library tier, and checked those by hand.
  - Types are not known, so "same name" in this counter is not F3's "same name and type".
  - Commons (10,884 files, proposal §2) and solutions were not measured.
    Every migration count here is a lower bound for this tree only.

## 3. Findings, most severe first

### named-1 — serious, loud — positional application cannot be withdrawn, because function types have no input names

**Claim.**
§3.5 says positional application "is either withdrawn or kept as sugar in a few places".
Withdrawing it is not available.
Every call through a function-typed value has to stay positional, because a function type carries no input names to call it by.

**Witness.**

- The parser never gives a function type's input a name: `optionallyNamedType` is `MkOptionallyNamedType emptyAnno <$> annoHole (pure Nothing) <*> annoHole type'` (`jl4-core/src/L4/Parser.hs:2133-2138`).
- `GIVEN f IS A FUNCTION FROM x IS A NUMBER TO BOOLEAN` is a parse error, "unexpected IS" (`named/pD-namedfun.l4`).
- A named call on a function-typed input, `cmp2 WITH applicant IS p, threshold IS 20`, is refused with "you have not supplied these inputs: an unnamed input of type Person (this is most likely an internal error)" (`named/p1-hof.l4:35`).
- The prelude's combinators call their function input positionally: `cons OF x, go xs` (`jl4-core/libraries/prelude.l4:45`), `f x FOLLOWED BY map f xs` (`:103`), `IF f x` (`:115`), `f x AND all f xs` (`:250`).
- Counted calls through a function-valued name (a function-typed `GIVEN`, a lambda binder, a section input or an opened field): legal 16, libraries 30, doc 4, ok 72, canon 1.

**Consequence.**
F8 can restrict only the calls of a rule _by its name_.
This is Swift's settled design.
SE-0111, status "Implemented (Swift 3.0)", says: "Function types may only be defined in terms of the types of the formal parameters and the return value."
Of a call through a function-typed value it says: "It will be an error to supply argument labels in this situation." ([SE-0111](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0111-remove-arg-label-type-significance.md), fetched by a helper and relayed to me.)
OCaml took the other branch and kept labels in function types.
Its manual's `h' f` example shows the cost: `h' g = g ~y:2 ~x:3` takes a function labelled `y` then `x`, and passing an `f` labelled `x` then `y` gives "This expression has type x:int -> y:int -> int but an expression was expected of type y:int -> x:int -> 'a" ([OCaml 5.2 manual, labels](https://ocaml.org/manual/5.2/lablexamples.html), fetched by a helper and relayed).
In L4 that branch would make `all` demand that its predicate's input carry one particular name.

So under F8 the `GIVEN` order of a rule stays significant whenever the rule is passed as a value.
§3.1's "no author ever counts that position" (proposal line 116) holds for section inputs, and not for F8.

**Repair.**
Write F8 as Swift does.
Named-only applies to a call of a rule by its name.
A function value has an unnamed type and is called by position.
"Positional withdrawn" comes off the table.

### named-2 — serious, silent under F8 — a rule passed as a value takes whatever input its name finds in scope

**Claim.**
Line 193 offers a reading of F6: "a use of a rule fills what it can from scope and is a value of whatever is left unfilled".
Under that reading, with every input a sink, which input stays open depends on what happens to be in scope.
For an asymmetric relation, the answer flips silently.

**Witness, a program.**
`named/pA-asym.l4` defines `` `is a parent of` parent child ``.
A rule whose subject is "a child of the intestate" names its input `child` and wants that child's children.

- Under the reading, the author writes ``filter `is a parent of` people``.
  `child` is in scope, so it fills the callee's `child` and leaves `parent` open.
- I wrote out both elaborations by hand and ran them.
  The intended one gives `LIST "bob", "cat"`.
  The one the reading produces gives `LIST "zoe"`, the child's parent.
  Both run with exit 0.
- Today the author's form is loud: `named/pA2-author-form-today.l4:14` gives `check/type-mismatch`, exit 1.

**Witness, the corpus.**
I checked the same-file and library tier of "a rule with inputs passed bare as an argument" by hand: 74 sites (canon 19, legal 1, libraries 2, doc 9, ok 43).
73 pass a one-input rule.
The other is `` `add numbers` `` with two inputs (`ok/prefix-not-mixfix.l4:58`).
At 3 of the 74, the callee's input name is in scope, so "fill what it can" would consume the only input:

- `jl4/examples/legal/british-citizen-act.l4:152`, `` `for father or mother of` p `is a British citizen (variant)` ``.
  This is a self-reference inside the rule whose own input is `p`.
  Filling `p` from the caller replaces "is the father or mother a citizen" with the person's own citizenship.
  If the checker refuses the resulting `BOOLEAN` where a function is expected, this is loud.
  If the fill is chosen by the expected type, it is correct, but only by inference order.
- `ok/prefix-not-mixfix.l4:36` and `:40`, `` `apply predicate` OF `is adult`, person `` with `person` in scope.

**Repair (my proposed rule for "a rule used as a value").**

- A bare reference to a rule is always a call, and is filled.
- To pass a rule as a function, write a lambda whose binders name the inputs left open, for example ``filter (GIVEN parent YIELD `is a parent of`) people``.
  The binder fills `parent` by name and the scope fills `child`.

Tested against the corpus:

- The 74 verified bare sites each gain a lambda.
- The 27 eta-lambdas already in the tree (`GIVEN x YIELD f x`) get shorter.
  18 of them already name the binder after the callee's input, 16 of those in canon.
- The three in-scope sites become loud until rewritten, and never silent.
- `ok/section-given-reader-as-value.l4` changes source (`map (GIVEN n YIELD bump) …`), not answer.

This is the Dhall shape, unverified because the fetch of the Dhall language tour failed: a function takes its argument explicitly, and record completion supplies defaults.
It needs no type-directed choice between "call" and "value".

### named-3 — serious, silent under F8 — recursion removes the "an unfilled input is an error" safety net

**Claim.**
§3.2 says "a misspelt name is still an error and never a request parameter" and "a use that cannot be filled is an error at the use".
Take F8 with F1 reopened (its sources include "the caller's own `GIVEN`s", line 154).
At a call to the rule itself, every input of the callee is in scope under its own name and type, because those inputs are the caller's own.
So omitting an argument there is never an error: it silently passes the current value.

**Witness, a program.**
`named/pB-recursion.l4` has a running total `` `total paid` `paid so far` instalments ``.

- Relying on fill, the author writes `` `total paid` WITH instalments IS rest `` and forgets the running total.
- The fill supplies `` `paid so far` `` unchanged.
  Written out by hand, the result is `0` where the intended rule gives `600`, exit 0.
- Today the same line is loud: `named/pB2-author-form-today.l4:7` gives `check/missing-named-arguments`, exit 1.

**Witness, the corpus.**
Counted self-calls of a rule:

- 190 in the four groups (legal 9, libraries 90, doc 35, ok 56), and 13 in canon.
- 89 of the 203 have two or more arguments.
- 71 of those 89 pass at least one argument through unchanged under its own name and change another (libraries 34 of 46: the prelude's `go acc l` helpers).
  That is the shape in which an author relying on fill leaves out the unchanged ones, and a forgotten changed one cannot be told apart from them.
- The four groups' "capture-prone" slots are 226: the input name is in scope, but a different argument is passed.
  The recursion examples dominate them: `factorial (n - 1)`, `` `sum of list` rest `` (`named/counts.json`, examples `capture-prone:given` and `recursive`).

**Repair.**
No fill from the caller's own inputs at a call into the caller's own strongly connected component of mutually recursive rules.
At such a call, every input is written.
This is cheap, because recursive groups are already a unit for discharge ("Recursive groups are discharged as a block", `PROPS-REDTEAM-2026-09-03.md` §2.2).

### named-4 — serious, design gap — F8 is not independent of F1

**Claim.**
§3.5 says that under F8 "filling is purely a property of calls, with no special status for section inputs anywhere" (line 191).
F1's first option, R2 as ruled, is "only a section input of the caller, or a `WITH`" (§3.2).
That option cannot be stated without the special status §3.5 removes.

**Consequence.**
F8 entails F1 reopened, or no filling at all.
Findings named-2 and named-3 therefore come with F8; they are not a separate choice to be made at F1.

**Repair.**
Say in §6 that F8 decides F1.
Alternatively, keep a "factored" mark on elaborated inputs and fill only those, which brings back the special status and with it F2.

### named-5 — serious, mixed loud and silent — "a name in lexical scope" has more than one answer today

**Claim.**
Layer 2 fills "from a name in scope at the use with the same name and the same type".
For two such names, today's resolver gives different answers depending on how they are bound.
None of those answers matches the mitigation on line 260, "warn when the filling name shadows a farther name of the same type", which presumes the innermost name wins.
Under F8 every input is a sink, so every one of these pairs becomes a fill decision.

**Witness.**

- A lambda binder against the enclosing rule's same-named, same-typed `GIVEN`: `check/ambiguous-identifier` (`named/pC-shadow.l4:15`).
- A `WHERE` local or `LET` against the `GIVEN`, read directly: ambiguous (`named/pF2-where.l4:3`, `:16`).
  This agrees with `IMPLICIT-PROPS-DESIGN.md:1375`, "A `WHERE`/`LET` local and the function's own `GIVEN` of one name are an `AmbiguousTermError` today".
- The same pair, read from inside a sibling `WHERE` local: no error, and the `GIVEN` wins silently (`named/pF-where.l4` prints `1`, not `5`; `pF2-where.l4:12` gives no diagnostic).
- A `GIVEN` against a same-named top-level constant: the `GIVEN` wins silently (`named/pE-toplevel.l4` prints `30`).
- `doc/reference/syntax/field-opening.md:139-141` states a third rule: "the first thing that binds it wins: 1. a `WHERE` or `LET` local of the body".
- The proposal's list of sources (line 154) leaves out top-level and imported definitions.
  It does not say whether they count.
  Measured in the same file only: 8 call sites (doc 4, ok 4) where the input's name is a top-level constant of the file and a different argument is passed.

**Repair.**

- Filling uses exactly the resolver a bare read uses, and two candidates make an error.
- First fix the silent read through a sibling local (pF).
- Say that top-level and imported definitions are not sources.

### named-6 — serious (a factual error in §3.5) — mixfix calls are positional, not named

**Claim.**
Line 197 says "Mixfix names already carry their argument names … as Smalltalk and Objective-C keyword selectors do".
The L4 half is wrong.
The comparison with Smalltalk also points the other way.

**Witness.**

- ``"alice" and "bob" `have a baby named` "carol"`` writes none of the inputs `mom`, `dad` or `kid` (`doc/reference/functions/README.md:23-35`).
  The keyword `and` sits between two arguments, and the first argument has no keyword before it.
- It parses as `App and ["alice", "bob", `have a baby named`, "carol"]` (`named/mix.l4`, `ast` dump).
- Its named form is keyed on the first keyword.
  `and WITH kid IS "c", mom IS "a", dad IS "b"` runs; `` `have a baby named` WITH … `` gives "could not find a definition" (`named/mix.l4:9`, first run).
- Smalltalk and Objective-C, from memory and not fetched: a keyword selector such as `at:put:` is one name.
  Its arguments come in fixed order and cannot be reordered or omitted, so a keyword message is a positional call with the name interleaved, as Agda's mixfix `_and_have a baby named_` is.
- Line 198 says "Operators … stay positional; the variant is about rules".
  User-defined operators in L4 are mixfix rules, for example `x APPEND y MEANS CONCAT x, y` (`prelude.l4:79`).
  The tree holds 184 mixfix definitions and 598 positional mixfix calls, canon included.

**Consequence.**
A mixfix call cannot take part in filling, because leaving a slot out breaks the word pattern the parser matches.
Under F8, mixfix is the positional sugar, and the words do the job that labels do.

**Repair.**
Rewrite line 197 to say that, and line 198 as "built-in operators and mixfix rules stay positional".

### named-7 — minor — what migration to F8 would cost: rule calls are 99% positional

**Claim.**
The proposal says "positional calls are the majority", citing R1's "on the order of a thousand all-named `WITH` sites".
That understates it.
Nearly all of that thousand are record constructions, not rule calls.

**Witness** (`named/counts.json`):

|                                    | legal | libraries | doc |    ok | four groups |  canon |
| ---------------------------------- | ----: | --------: | --: | ----: | ----------: | -----: |
| positional rule calls              |   234 |       450 | 857 | 2,114 |       3,655 | 10,242 |
| positional mixfix calls            |     4 |        29 |  64 |   309 |         406 |    192 |
| named (`WITH`) rule calls          |     0 |         0 |  21 |   116 |         137 |      0 |
| named record or enum constructions |    50 |        32 |  99 |   196 |         377 |    629 |
| positional constructor calls       |    49 |       214 | 302 | 1,099 |       1,664 |  1,155 |
| rule calls with 1 input            |   136 |       244 | 451 | 1,146 |       1,977 |  4,709 |
| rule calls with 2 inputs           |    91 |       126 | 171 |   442 |         830 |  1,806 |
| rule calls with 3+ inputs          |     7 |        80 | 235 |   526 |         848 |  3,727 |
| of which `YMD`                     |     0 |         0 |  16 |   207 |         223 |  1,009 |

Canon's style of named arguments is already one record input, built by name.
886 of its 1,060 top-level one-input rules take a record, for example `` `dishonestly within section 24` (`Dishonesty Facts` WITH … ) `` at `canon/sg/penal-code-1871/penal-code-general.l4:374`.
That idiom gets order-free, defaulted supply (a record field's `TYPICALLY`, W5) without any of findings named-1 to named-3, because a one-record rule is a one-input function and maps like any other.

**Cost of F8 with sugar**, the sugar being one-input rules, mixfix, function values, constructors and `YMD`.
The sites left to migrate are the calls of prefix rules with two or more inputs.
In the four groups that is 1,455 (830 + 848 − 223); in canon it is 4,524.
This is a lower bound, because commons is not measured.
Python's PEP 570 names the standing cost of named-only: "the library author cannot rename the parameter because it would be a breaking change" ([PEP 570](https://peps.python.org/pep-0570/), relayed).
In L4, with filling on top, a rename can also silently change what fills.

### named-8 — minor — `TYPICALLY` under F8: one omitted input, three possible outcomes

**Claim.**
U1 keeps a positional call complete: "a positional call or construction gives all of them" (`TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2).
Under F8 every call is named, so every defaulted input may be left out at every call.
With F7 = yes, an omitted input then means one of three things:

- the same-named, same-typed name in scope fills it;
- otherwise its default fills it;
- otherwise the use is an error (§3.2) or a function of that input (the line-193 reading).

Adding a `GIVEN rate` to a caller then silently overrides the `TYPICALLY` of every callee below it that has an input `rate`.

**Prior art.**
OCaml settles "omitted, or still to be supplied" syntactically.
The manual says: "The criterion for deciding whether an optional argument has been omitted is the non-labeled application of an argument appearing after this optional argument in the function type."
Otherwise, eliminating optional arguments needs "totally applying the function, omitting all optional arguments and omitting all labels for all remaining arguments" ([OCaml 5.2 manual](https://ocaml.org/manual/5.2/lablexamples.html), relayed).
The fetch found no text in the manual about a warning for an optional argument that cannot be erased.
Warning 16 (`unerasable-optional-argument`) appears in search results for ocaml.org's common-errors tutorial and on discuss.ocaml.org; I did not fetch those pages.
F8 leaves no non-labelled argument to play that part.

**Repair.**
Under F8, a scope name does not beat an ordinary input's `TYPICALLY`.
Only a `WITH`, or the caller's own factored section input, does (see F7 below).

## 3a. Prior art: what each system gained and lost in higher-order code

Each row says where its text came from.

| system                 | how inputs are supplied                                                                                                                                    | higher-order code                                                                                                                                                              | source                                    |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------- |
| Swift                  | labels required at a direct call, in declared order; a defaulted parameter may be left out                                                                 | function types carry no labels, and supplying a label through a function value is an error                                                                                     | SE-0111, quoted in named-1                |
| OCaml                  | `~x` and `?x`, matched by label: "the absence of label being interpreted as the empty label"                                                               | labels are in function types, so a function labelled in the wrong order is refused (`h' f`); an optional argument is erased only when a later non-labelled argument is applied | 5.2 manual, quoted in named-1 and named-8 |
| Python                 | keyword-only parameters after `*` (PEP 3102); positional-only parameters before `/` were added later                                                       | `map(f, xs)` calls positionally, so a required keyword-only parameter has to be bound first with a lambda or `functools.partial`; parameter names become API                   | PEP 570 quoted; the rest from memory      |
| Nix `callPackage`      | a function over an attribute set; `fargs = functionArgs f; allArgs = intersectAttrs fargs autoArgs // args;` fills by name from a package set at call time | a function over an attribute set is an ordinary one-argument function; a missing name aborts evaluation with "Function called without required argument"                       | `lib/customisation.nix` (master), relayed |
| Smalltalk, Objective-C | keyword selectors: one name, fixed order, nothing omitted                                                                                                  | blocks are positional (`value:value:`)                                                                                                                                         | from memory, not fetched                  |
| Ada                    | named association optional, positional first in a mixed call                                                                                               | —                                                                                                                                                                              | from memory; the RM 6.4 fetch failed      |
| Dhall                  | one argument, usually a record; `::` completion for defaults                                                                                               | uniform, since a record-argument function is a one-argument function                                                                                                           | from memory; the docs fetch failed        |

What this shows for L4:

- No system in the table keeps names through a function value and also accepts a function whose names differ.
  Swift drops the names.
  OCaml keeps them and refuses.
  Nix and Dhall avoid the question by giving every function a single argument.
- L4 today is Swift's design, since its function types have no input names (named-1).
- Canon's working style, one record input built by name, is the Dhall and Nix design (named-7).
- Only Nix fills by name from scope, and it does so at run time from one explicitly passed set, not from lexical scope.

## 4. Forks F1–F7

- **F1 (sources): R2 as ruled, for the base proposal.**
  The deciding reason is named-4: if F8 is ever taken, F1 reopened comes with it.
  It then has to bring named-3's exclusion of recursive calls and named-2's lambda rule with it.
- **F2 (sinks): section inputs now; the keyword-only marker later, opt-in.**
  The deciding reason is that making every input a sink is what produces named-2 and named-3.
  An opt-in marker confines both to inputs the author chose, and keeps the measured benefit where it is wanted.
  That benefit, inside rules with inputs, is the share of call sites whose every argument is a pun: legal 30 of 88, libraries 91 of 395, doc 43 of 199, ok 104 of 357, canon 1,351 of 2,766.
- **F3: name and type.**
  The deciding reason is that the checker already settles same-named overloads by type (TDNR), and `AmbiguousRootBinders` keys on `(spelling, typeKey)` (`IMPLICIT-PROPS-DESIGN.md` §11.4).
  Matching on type keeps filling and those checks agreeing about "the same input".
- **F4: not examined from this angle.**
- **F5: lean towards "the same input", not decisive from this angle.**
  Under F8 a restated input and a factored one look identical at the call, so making restatement an error buys nothing at call sites.
- **F6: the proposed default stands for the base proposal; under F8, take my rule.**
  In the base proposal, filling keyword-only inputs and leaving positional inputs as a function reproduces today's `ok/section-given-reader-as-value.l4`.
  Under F8, use "a bare reference is a call; pass a rule as a function through a lambda that names the open input".
  The deciding reason is named-2: a fill decided by what is in scope flips asymmetric relations silently.
- **F7: yes for factored section inputs, no for ordinary inputs under F8.**
  The deciding reason is R8's "filled in once per evaluation, every reader sees the same value".
  That needs a flowing section input to beat a callee's default.
  Extending the same priority to ordinary inputs is named-8.

**F8 itself: mixed, as today.**
Keep positional and named calls as they are, and let layer 2 fill only keyword-only inputs.
If Meng wants F8 anyway, the coherent form is Swift's: named-only for calls by name to prefix rules with two or more inputs.
Positional calls stay for one-input rules, mixfix, function values, constructors and `YMD`.
That form must take named-2's lambda rule, named-3's exclusion of recursive calls and named-5's one resolver.
The deciding reason is that 99% of rule calls are positional, and the language's working named style is already the one-record input.
F8's benefit to props, the punned calls inside rules counted at F2, is available through F2's marker without making every input a sink.

## 5. What I tried that the proposal survived

- **A lambda or quantifier binder accidentally filling an input.**
  The corpus has no site where a callee's input name is in scope as a lambda binder and a different argument is passed (the counter's `other-but-param-name-in-scope:lambda`: 0 in all five groups).
  There are 56 sites where the binder is passed to the same-named input, 46 of them in canon.
  A binder that shadows an outer name of the same name and type is already an ambiguity error (`named/pC-shadow.l4:15`).
  The nested-capture case is therefore loud, provided filling uses the same resolver (named-5).
- **The §5 argument that a shared name in L4 is usually a shared referent.**
  This holds strongly in canon.
  Where a callee's input name is in scope at a call, canon passes that name in 1,972 slots and something else in 36: 98%.
  It is weaker in the four groups, 521 against 226: 70%.
  The 226 are dominated by recursion (named-3) and by teaching examples with generic names, not by the legal-drafting collisions §2.3 of the 2026-09-03 red team warned about.
- **Filling, cost against benefit.**
  Inside rules with inputs, 21% to 43% of argument slots are puns: legal 55 of 137, libraries 242 of 666, doc 67 of 317, ok 144 of 558, canon 1,918 of 4,440.
  The prop-drilling saving is real, and it is concentrated where layer 2 already reaches when the author opts in.
- **Named-only and the export boundary.**
  The export schema is already keyed by input name ("keyed by (name, tier)", `PROPS-REDTEAM-2026-09-03.md` §2.10, R10).
  F8 would make internal calls match the request shape, which is a small gain and creates no new hazard.

## 6. Files

- Probes: `named/p1-hof.l4`, `pA-asym.l4`, `pA2-author-form-today.l4`, `pB-recursion.l4`, `pB2-author-form-today.l4`, `pC-shadow.l4`, `pD-namedfun.l4`, `pE-toplevel.l4`, `pF-where.l4`, `pF2-where.l4`, `mix.l4`.
- Counter: `named/strip_anno.py`, `named/showparse.py`, `named/analyse.py`, `named/dump1.sh`; results in `named/counts.json`.
  The 91 MB of stripped dumps (`named/sast/`) were deleted after the run; `dump1.sh` regenerates them.
