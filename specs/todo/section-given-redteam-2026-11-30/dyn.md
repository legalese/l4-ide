# Red team `dyn`: the dynamic-scoping objection, prosecuted

Reviewer id `dyn`, 2026-11-30, against `specs/todo/SECTION-GIVEN-FACTORING-PROPOSAL.md` in the worktree `/Volumes/transcend/src/l4wt/section-given-factoring` (`origin/unstable` at `5854b575c`).
The proposal is not built; every statement of what it would answer is my reading of its rules, and the rule is quoted where the reading is used.
Probes of current behaviour used `redteam/l4-snapshot`; the probe files and the corpus scanner are in `redteam/dyn/`.

## 1. Verdict

**WEAKENS.**
The proposal's §5 distinction (static, declared, check-time, callee has no free variable) genuinely removes the run-time half of the objection, but layer 2 with F1 reopened, and the named-only variant §3.5 more so, keeps the other half: a coincidence of names is a binding, nothing at the call shows it, and an edit somewhere else changes it with exit 0.
Layer 1 alone survives this angle; layer 2 survives only if a fill is tied to a declaration's identity and not to a spelling, and every other fill is written at the call.

## 2. What the traditions gave up, as mechanisms

The objection bundles five different failures.
Sorting them matters, because §5 of the proposal answers the first and is read as answering all five.

| id  | mechanism                                                                                                                                                                 |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| M1  | **Run-time lookup.** A free name is resolved on the call stack when it is forced, so a closure or a thunk sees whoever happens to be running.                             |
| M2  | **Coincidence is a binding.** Two names that were chosen independently and happen to be spelled alike are connected, with no declaration of intent at one end or at both. |
| M3  | **Nothing at the use.** The reader of a call cannot see from its text that an argument is passed, or which.                                                               |
| M4  | **Edits act at a distance.** Renaming a bound name, moving a definition, or adding a name to a scope changes what some other code receives, and the result still checks.  |
| M5  | **The name is the interface.** A parameter's spelling, which every other part of the language treats as private, is what outside code keys on.                            |

Sources for the table below are in §2.1.
A claim about another language that §2.1 does not quote is my recollection and was not fetched in this session.

| tradition                                    | what was given up or fenced                                                                                              | mechanism          | does "static, declared, check-time" remove it?                                                                                                                                         |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ | ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| LISP 1.5, the funarg problem (Moses 1970)    | a function passed or returned as a value saw the bindings of its caller, not of its definition                           | M1, M2             | M1 yes. M2 on the callee side yes (the callee has no free name). M2 on the caller side no: under F1 reopened any caller name is a source.                                              |
| Emacs Lisp, `lexical-binding`                | default dynamic binding of every `let` and parameter; kept only for variables declared special with `defvar`             | M1, M2, M4         | M1 yes. What Emacs kept is declared **at the variable**, so both ends agree to it; F1 reopened declares only the sink.                                                                 |
| Common Lisp `special`, `*earmuffs*`          | dynamic binding survives only under a declaration, and the community added a spelling so every use shows it              | M2, M3             | The proposal has the declaration at the sink and no mark at the source or the use.                                                                                                     |
| Perl `local` against `my`                    | `local` gives a global a temporary value for a dynamic extent; `my` is the taught default                                | M1                 | Yes.                                                                                                                                                                                   |
| Scala 2 implicits to Scala 3 `given`/`using` | one keyword for conversions, parameters and sources; any `implicit val` a source; resolution hard to predict and to read | M3, plus ambiguity | Scala 3's answer was to mark **both** ends (`given`, `using`) and resolve by type, so a local's spelling does not matter (that an ordinary local is never a source is inferred, §2.1). |
| GHC `ImplicitParams`                         | already static, typed and marked with `?` at both ends; still little used                                                | M4, M5             | No: this is the proposal's own family, and its pitfalls are static ones (§2.2).                                                                                                        |
| React context against props                  | context is opt-in at both ends (a Provider, a `useContext` of one context object) and the docs advise props first        | M3                 | Context is keyed by an object's identity, not by a prop's spelling; F1 reopened keys by spelling.                                                                                      |
| AngularJS injection by argument name         | the injector read a function's parameter names; a minifier renamed them and the program broke                            | M5                 | No. Any tool or person that treats a local's name as private re-creates it (§3, `dyn-4`).                                                                                              |

So the proposal's §5 sentence "the rows of the first family's failures do not arise" is true of M1 and of callee-side M2, and those are real gains.
M2 on the caller side, M3, M4 and M5 are untouched by moving the lookup to check time, because none of them is about when the lookup happens.

### 2.1 Sources

The quotes below were fetched on 2026-11-30 by a research helper and relayed to me; I did not re-fetch them.
The helper's full hand-back is `redteam/dyn-primary-sources.md`.

- **Moses 1970.** "The Function of FUNCTION in LISP, or Why the FUNARG Problem Should be Called the Environment Problem", MIT AI Memo 199, June 1970 (`dspace.mit.edu/handle/1721.1/5854`).
  Abstract: "A problem common to many powerful programming languages arises when one has to determine what values to assign to free variables in functions."
  Only the abstract was read.
- **Emacs Lisp.** Manual, "Variable Scoping": "The old dynamic-only Emacs Lisp dialect is still the default in code loaded or evaluated from Lisp files that lack a dialect declaration. Eventually the modern dialect will be made the default." `variables.texi`: "Dynamic variable bindings have their uses but are in general more error-prone and less efficient than lexical bindings". NEWS.30: "Lexical binding avoids some name conflicts and allows the compiler to detect more mistakes". `lexical-binding` arrived opt-in in 24.1. So the proposal's "Emacs Lisp moved to lexical binding" (§5) is right about direction and overstated about completion: it is a per-file opt-in that the compiler now warns about omitting.
- **Common Lisp.** CLtL2 (`cs.cmu.edu/Groups/AI/html/cltl/clm/node12.html`): "Purely as a matter of convention, all global variables used by Common Lisp have names beginning and ending with an asterisk."
  The rationale is in Seibel, Practical Common Lisp ch. 6: "If you always name global variables according to the \* naming convention, you'll never accidentally use a dynamic binding where you intend to establish a lexical binding."
  No rationale was found in the HyperSpec.
- **Perl.** `perlsub`: "WARNING: In general, you should be using my instead of local, because it's faster and safer." `perlfaq7`: "local() doesn't make what you think of as private, local variables. It gives a global variable a temporary value."
- **Scala 3.** Reference, "Contextual Abstractions" (`docs.scala-lang.org/scala3/reference/contextual/index.html`): "Being very powerful, implicits are easily over-used and mis-used."; "Passing an argument to an implicit parameter looks like a regular application f(arg)."; "failed implicit searches often give very unspecific error messages."; and over-reliance on implicit imports "often leads to inscrutable type errors". That an ordinary `val` or parameter is never a context-argument source in Scala 3 was not found as one sentence; it is inferred from the `given`/`using` rules, and the legacy `implicit` modifier still works.
- **GHC.** Users' guide, "Implicit parameters": quoted in §2.2.
- **React.** `react.dev/learn/passing-data-deeply-with-context`: "Start by passing props... It may feel like a slog, but it makes it very clear which components use which data!" and context is "too easy to overuse". Legacy docs: "Apply it sparingly because it makes component reuse more difficult."
  That context is keyed by a context object and not by a name is from memory.
- **AngularJS.** Developer guide, Dependency Injection (text from `code.angularjs.org/1.8.3/docs/partials/guide/di.html`): "However this method will not work with JavaScript minifiers/obfuscators because of how they rename parameters." and, of `ng-strict-di`, "Strict mode throws an error whenever a service tries to use implicit annotations."
- **Kotlin.** `kotlinlang.org/docs/context-parameters.html`: "Kotlin matches them by their type."
  KEEP-0367 on why context receivers were replaced: "One of the main objections to the previous design was the potential scope pollution".
- **Nix.** `nix.dev/tutorials/callpackage`: "For every attribute in the function's argument, callPackage passes an attribute from the pkgs attribute set if it exists."
  The documented failure is loud (a missing attribute "will produce an error").
  A documented silent pitfall with defaulted arguments could not be verified; where this report mentions one it is a recollection.
- **OCaml.** Manual grammar (`ocaml.org/manual/expr.html`): `argument ::= … | ~ label-name | ~ label-name : expr`; example `let x = 3 and y = 2 in f ~x ~y`.
  The manual has no sentence saying that `~x` at a call means `~x:x`; that is my reading of the grammar and the example.

### 2.2 The property F1 reopened gives up, stated exactly

In every row of the proposal's own §5 table, renaming an ordinary local variable or an ordinary parameter of the caller, consistently, either changes nothing or is an error.
Type classes, Scala 3 and Kotlin fill by type, so a local's spelling is irrelevant.
GHC's `?x` is a separate namespace: an ordinary `x` is never a source, and `?x` can only be bound by `let ?x`.
Coq and Lean section variables are fixed inside the section and explicit outside it; no call is filled from the caller's locals.
OCaml's `~x` is written at the call, so renaming the local `x` makes `~x` an unbound-variable error.
The statements in this paragraph about GHC's `?x` namespace and about Coq and Lean are recollection, not fetched.
Nix `callPackage` fills from one designated attribute set, not from the lexical scope of the call.

F1 reopened, as written ("any name lexically in scope at the use: the caller's own `GIVEN`s, its section inputs, a `WHERE`/`LET` local, a lambda or quantifier binder, a field opened from a record input", §3.2), is therefore not "going further than the prior art in two respects" (§5).
It gives up alpha-equivalence for the caller: two rules that differ only in the consistent spelling of a bound name can give different answers, and both check.
I know of no statically typed language in the proposal's table that has given that up; the systems that have (AngularJS's injector, §2.1; JavaScript's `with` and PHP's `extract`, from memory) are the cautionary ones.
That is the precise sense in which the objection lands.

GHC `ImplicitParams` is the closest relative, and its lesson is not about dynamic scope at all.
Its users' guide (`ghc.gitlab.haskell.org/ghc/doc/users_guide/exts/implicit_parameters.html`) records these, all static:

- Whether a helper has a type signature decides which binding of `?acc` it sees: "Adding a type signature dramatically changes the result! This is a rather counter-intuitive phenomenon, worth watching out for." (`len1 "hello"` is 0, `len2 "hello"` is 5.)
- "GHC applies the dreaded Monomorphism Restriction (section 4.5.5 of the Haskell Report) to implicit parameters", so a `let`-bound `y = ?x + 1` reads the `?x` at its definition or at its use depending on whether it has a signature (9 against 14 in the guide's example).
- Bindings are "a non-recursive group" and "neither polymorphic or recursive", and "You can't have an implicit parameter in the context of a class or instance declaration."
- That `?x` names are not qualified by module, so two libraries' `?x` collide, is from memory.

In each case the program is fully typed and resolved at compile time, and the surprise is that whether an intermediate definition **carries** the parameter decides which binding the code beneath it receives.

The L4 analogue is exact: under layer 1, whether an intermediate rule carries an input is decided by where it is written (inside or outside the section), and that decides whether a value passes through it or is re-filled from whatever is in scope at the next call.
That is `dyn-3` below.

## 3. Findings

### dyn-1 (serious; silent; holds on both branches of F1) — two sections' same-named inputs merge at a call, where today each keeps its own value

**Claim.**
The proposal keeps R3 in layer 1 ("two sibling sections that declare the same name declare two inputs (R3, unchanged)", §3.1) and voids it in layer 2, because the fill rule matches on spelling: "each keyword-only input the use does not supply is filled, at check time, from a name in scope at the use with the same name and the same type" (§3.2).
Under "R2 as ruled" a source is "a section input of the caller", and the caller's section input is such a name whether or not it is the same declaration as the callee's.

The proposal's gloss on that fork is "so a same-section call fills; a call from a rule in another section whose own `GIVEN` happens to share the name does not".
That sentence excludes a caller's own rule `GIVEN`; it does not exclude a caller's **section** input of the same spelling declared by a different heading, so the reading below is mine.

**Witness.**
`dyn/p1a.l4`, byte for byte:

```l4
§ `Limits`
    GIVEN threshold IS A NUMBER TYPICALLY 21

GIVEN age IS A NUMBER
GIVETH A BOOLEAN
`is of age` age MEANS age AT LEAST threshold

§ `Scheme`
    GIVEN threshold IS A NUMBER TYPICALLY 18

GIVEN age IS A NUMBER
GIVETH A BOOLEAN
`may join` age MEANS `is of age` age AND threshold AT LEAST 0

#EVAL `may join` 19
```

Today: `l4-snapshot run p1a.l4` gives `Result: FALSE`; each section's rule reads its own `threshold`, so 19 is tested against `Limits`' 21, as `section-given.md:142-147` documents ("each takes its own `TYPICALLY` value").
Under the proposal, on my reading of the quoted rule: `Scheme.threshold` is in scope at the call, same name, same type, so the call elaborates to `` `is of age` age WITH threshold IS threshold `` and the answer is TRUE, with 18 used as the legal age where `Limits` says 21.
The same text, FALSE before and TRUE after, exit 0 both times.
The second half: `dyn/p1b.l4` replaces the directive with ``#EVAL `may join` WITH age IS 19, threshold IS 18``, and today that is refused with `check/ambiguous-root-binders` ("needs more than one section input spelled `threshold` and there is no way to say which of them a value is for", naming `Limits.threshold` and `Scheme.threshold`).
Under my reading the refusal has nothing to fire on, because the call has already merged the two.

The legal shape is the one R3 was ruled for: "for the purposes of Part 2, 'relevant date' means the date of the application; for the purposes of Part 3, 'relevant date' means the date of the grant", both `DATE`.
A Part 3 rule that calls a Part 2 rule evaluates Part 2 at Part 3's date.
This is the witness of rejected alternative 13 (`PROPS-REDTEAM-2026-09-03.md` §5 item 13: one binder per module "merges silently the statute's 'for the purposes of sections 1 and 2 … sections 3 and 4' when the two are same-typed inputs, which is the case where they must not merge"), returning through the call instead of through the declaration.

**It is also a contradiction inside the proposal.**
§2 says the third row of its issue table "is hygiene that any design needs: resolve by `Unique`, never by spelling" (#956, #960, #982).
Layer 2's fill rule is resolution by spelling by definition.
And once layer 1 has desugared a section `GIVEN` into a parameter of each rule, nothing in the elaborated program says whether two rules' `threshold` parameters came from one declaration or from two, so the acceptance bar's hand-threaded twin (§8.3) cannot tell the two cases apart either.

**Cheapest repair.**
A fill is automatic only when the caller's parameter and the callee's parameter elaborate from the **same section declaration** (the heading's binder, by `Unique`, including an ancestor's).
Same spelling from a different declaration is not a fill; each keeps its own value, a root that supplies the name is still refused, and the way out is today's (`g WITH threshold IS threshold`, the bridge).
This makes the rename of a section input one edit at one declaration, so it cannot half-happen.

### dyn-2 (serious; silent; F1 reopened and §3.5) — alpha-renaming a binder or a local changes the answer

**Claim.**
With `WHERE`/`LET` locals and lambda, quantifier and pattern binders as sources, the spelling of a bound name decides what a callee receives.
Renaming it, a refactor every reader and every tool treats as meaning-preserving, changes the answer in either direction, with no diagnostic.

**Witness A: an existing program changes its answer.**
`dyn/p2b.l4`, which runs today:

```l4
IMPORT prelude
DECLARE Person HAS name IS A STRING, age IS A NUMBER

§ `Eligibility`
    GIVEN applicant IS A Person

GIVETH A BOOLEAN
`is of age` MEANS applicant's age AT LEAST 21

GIVEN household IS A LIST OF Person
GIVETH A BOOLEAN
`every member is of age` household MEANS
    all (GIVEN applicant YIELD `is of age`) household

alice MEANS Person WITH name IS "Alice", age IS 40
bob MEANS Person WITH name IS "Bob", age IS 10
#EVAL `every member is of age` WITH household IS (LIST alice, bob), applicant IS alice
```

Today: `Result: TRUE` (the lambda binder does not reach the callee; the section's `applicant`, Alice, is tested twice).
Under F1 reopened, on my reading ("a lambda or quantifier binder" is a source, and it is the nearest `applicant`): FALSE, because Bob is 10.
The proposal's §3.5 calls this the case "turned into the common case".
Whichever answer is the intended one, the same source text gives TRUE before the change and FALSE after, exit 0 both times, and nothing in the migration would flag it.
Now rename the binder to `member`: the answer goes back to TRUE under the proposal, again silently, because the section's `applicant` fills instead.
No fixture I found pins today's answer for this shape: `ok/section-scoping-param-not-shadowed.l4` pins a parameter beating a section definition inside its own body, which is a different thing.
That is the hazard the proposal itself names in §5 ("rename a caller's `issuer` and a same-named outer name, if there is one, fills instead, silently"); the witness shows it needs no unusual program.

**Witness B: a `WHERE` local.**
`dyn/p3.l4`:

```l4
GIVETH A BOOLEAN
`check2` MEANS `is of age`
    WHERE applicant MEANS Person WITH name IS "Kid", age IS 3

#EVAL `check2` WITH applicant IS alice
```

Today: TRUE (the local is not read by `is of age`).
Under F1 reopened, on my reading ("a `WHERE`/`LET` local" is a source): FALSE, and the `WITH applicant IS alice` at the root reaches nothing.

**Witness C: a pattern binder, from the corpus's own style.**
`jl4/examples/canon/sg/succession/cleanroom/probate-administration-act.l4:2440-2443` binds `WHEN JUST p THEN … `the date of death of` p`, and the same file has 22 rules whose input is `p IS A Person` (§4 below).
The proposal's list of sources does not say whether a `CONSIDER … WHEN JUST p` binder is one; if it is, every such `p` captures every callee's `p`, and if it is not, the rule for which binders count is one more thing a reader has to know.

**Is it silent?**
Yes in all three: a wrong answer, exit 0.

**Mitigations tested.**

- _Name and type (F3)._
  Does not help: in A and B the types are identical, as they will be whenever the names were chosen for what they hold.
  It also makes one case worse, `dyn-5`.
- _Warn when the source is a local or a binder._
  Under §3.5 that warning fires on the idiom the variant exists to enable, so it will be switched off or ignored.
- _Warn when the filling name shadows a farther name of the same type._
  This catches the state before the rename in witness A (binder `applicant` hides section `applicant`) and says nothing after it, when the damage is done.
  It would have to be an error, and then it is the "enforced earmuff" of rejected item 3.
  That item's witness was that the lint guarded "a capture hazard that cannot occur once names resolve statically"; under F1 reopened the hazard can occur again, so the witness no longer holds and the rule is back on the table.
- _IDE inlay and hover._
  Real, but it reaches only a reader in the IDE.
  A pull-request diff that renames a binder shows no change on the call line whose meaning changed; `l4 run`, a printed listing and a model writing or reviewing an encoding as text see nothing.
  Most of this corpus is written and reviewed as text.

**Cheapest repair.**
Sources are declarations only, never locals or binders; a local is passed by a pun that is written: `` `is of age` WITH applicant ``, short for `WITH applicant IS applicant`.
The pun costs one word, shows the reader that a value is passed (M3), and turns a rename into an unknown-name error at the call (M4).
It is OCaml's `~x` (and, from memory, the field shorthand of Rust and JavaScript), and it is not the authored `TAKING` of rejected item 4, which was a signature annotation; this is an argument.

### dyn-3 (serious; silent) — a fill that falls back to `TYPICALLY` turns every rename and every move into a silent default

**Claim.**
"Precedence, highest first: `WITH` at the use; a same-named, same-typed name in lexical scope at the use; `TYPICALLY`; error" (§3.2).
So when the sink has a default, the absence of a source is never an error.
Any edit that removes the source (renaming it at either end, moving the caller out of the scope that held it, changing its type) silently replaces the caller's value by the default.

**Witness.**
Take `dyn/p1a.l4` under the proposal and rename `Scheme`'s input to `` `minimum age` ``, leaving the call alone.
On my reading the call `` `is of age` age `` no longer has a `threshold` in scope, so it takes `TYPICALLY 21`.
Before: 18. After: 21. Both check; neither warns.
The same happens when `may join` is moved from `§ Scheme` to a section with no `threshold`, which is the "refactor that moves a rule between sections".
And when it is moved to a section whose `threshold` means something else (a spending threshold, also `NUMBER`), it is filled from that.

This is the static cousin of the GHC pitfall in §2.2: which value a callee gets depends on whether the code in between happens to carry the input, and carrying it is decided by placement.
Nix `callPackage` has the same shape for an argument with a default, by my recollection only; the helper could not find it documented (§2.1).

**Across `IMPORT` it is a compatibility hazard.**
Layer 1 puts section inputs in the type so they "cross `IMPORT` with the rule" (§3.1).
A library that adds a section input with a default to an existing rule, say `amount IS A NUMBER TYPICALLY 0`, is source-compatible by design.
In an importing module whose calling rule happens to have its own `amount IS A NUMBER` in scope, the upgraded call is now filled with the importer's `amount` (F7's proposed default: scope beats `TYPICALLY`).
The importer's answers change on a library upgrade with no edit and no diagnostic in the importer.
A library's input names become part of its public interface (M5), in a namespace shared with every importer's parameter names, and unlike its rule names they cannot be qualified.

**Repair.**
With `dyn-1`'s repair (fill by declaration identity) the rename case disappears, because one declaration is renamed once.
For the rest: an input that has a `TYPICALLY` and is not supplied at a call from inside a rule is shown as defaulted, and the fills of a file are written to a golden (see §5), so the before and after differ in a reviewed file.
F7 should not be decided by "scope beats default" alone; see §4.

### dyn-4 (serious for §3.5; loud at run time at best, silent at worst) — named-only makes a forgotten argument on a recursive call unreportable

**Claim.**
Under §3.5 "every input of every rule is keyword-only" and so every input is a sink.
Inside a rule's own body all of its inputs are in scope by construction, with the right names and types.
So a recursive call that omits an argument can never be the error "this input is not supplied"; it is always filled with the unchanged value.

**Witness, from canon.**
`jl4/examples/canon/sg/succession/sg-isa.l4:134-138`:

```l4
GIVEN p IS A Person
GIVETH A BOOLEAN
`a survivor stands in the line of` p MEANS
    p's `survived the deceased`
    OR any (GIVEN q YIELD `a survivor stands in the line of` q) (p's `issue`)
```

Under §3.5 the call must become `` `a survivor stands in the line of` WITH p IS q ``.
Write it as `` `a survivor stands in the line of` `` and, on my reading of §3.2's rule applied to every input, `p` fills from the enclosing `p`, so the rule asks about the same person for each child.
It checks.
At run time it answers correctly when `p` survived or has no issue, and for a predeceased `p` with issue, the one case the rule exists for, it calls itself on the same `p` without end, which the evaluator stops at its step limit.
So the failure is never a check error, is invisible on the easy test cases, and is a run-time stop on the hard one; where the unchanged argument does not feed the recursion's own guard (an accumulator, a `portion`, a `` `the day` ``), it is a wrong answer instead.

**Measured.**
My scanner (§4) found 17 call slots in `legal/` and `canon/` where the caller has a same-named, same-typed `GIVEN` and deliberately passes something else; 11 of the 17 are self-recursive calls (`sg-isa.l4:136, 264`, `wills-act.l4:710, 755`, `regcf.l4:719`, `regcf-denovo.l4:444, 453`, `regcf-wizard.l4:93`, `penal-code-general.l4:328`).
Recursion is exactly where "same name, same referent" is false by construction: the point of the call is that the referent changes.

**A category error underneath.**
The prior art §3.5 cites for named-only calling (Smalltalk and Objective-C keyword messages, Swift labels, Python keyword-only parameters, Ada named association) names arguments; none of them fills an omitted one from scope.
Only Nix `callPackage` does, and from one designated set.
"Every input is named" and "every input is fillable" are two decisions, and §3.5 takes the second as a consequence of the first ("F2 disappears: every input is a sink, because every input is keyword-only").

**Repair.**
Decide F8 without it implying F2.
Named-only calling is compatible with this report; named-only filling is not.
Keep a class of inputs that fill (those from a section declaration) distinct from inputs that are merely named.

### dyn-5 (serious; silent) — "name and type" converts a type error into a silent non-fill, and primitives give the type no grip

**Claim 1.**
F3's proposed default, "name and type", does not say what happens when the nearest same-named name has a different type.
Either the fill skips it and takes a farther name, or it finds no source and takes `TYPICALLY`.
Both are silent.

**Witness.**
`doc/reference/syntax/section-given.md:264-309` documents exactly this shape as the bug #956: `rate` is a `NUMBER` section input with `TYPICALLY 0.05`, and a `WHERE` line binds `rate` to the text `"5 percent"`.
With the `WITH rate IS rate` written, today's checker reports "is expected to be of type NUMBER but is here of type STRING".
Under the proposal the natural spelling drops the `WITH`:

```l4
GIVETH A NUMBER
bad MEANS scaled
    WHERE
        rate MEANS "5 percent"
```

On my reading of "the same name and the same type", the `WHERE` `rate` is not a source, so `scaled` gets the section's `rate` if the skip reading is taken, or 0.05 if not.
The author who wrote a local called `rate` three lines from the call believes it is the rate.
Name-and-type is therefore less safe than name-only here: name-only would report the mismatch.

The language's "one name, several types" idiom (`section-given.md:105-140`, fixture `ok/section-given-tdnr.l4`) pulls the other way, since it wants resolution by type among same-named candidates.
The proposal has to choose, and say so.

**Claim 2.**
The type is a real discriminator only for record types.
Measured with `dyn/scan2.py` over `legal/` and `canon/` (69 files, 1,567 definitions with a `GIVEN`): 728 of 2,389 typed `GIVEN` slots are `NUMBER`, `BOOLEAN`, `STRING` or `DATE`, bare or under `MAYBE` or `LIST OF`.
For those, "same type" is close to no condition.
`` `the date` IS A DATE `` is an input of 17 rules in `ofek-catala.l4`, 9 in `ofek-pay.l4` and 7 in `probate-administration-act.l4`; `mcc IS A NUMBER` of 13 in `uob-ladys-solitaire.l4`.

**Claim 3: opened fields as sources.**
The proposal lists "a field opened from a record input" as a source.
By `doc/reference/syntax/field-opening.md:39-59` every field of every record-typed input of a rule, own or section, is a bare name in its body.
So every field name of `Person` (`age`, `name`, a date of birth) is a filler for any callee input of that spelling and type, and field names are the most generic names in the corpus.
Adding a field to a `DECLARE`, possibly in an imported module, then changes fills in every rule that takes that record, with no edit near any of them.

**Repair.**
The name selects the source and the type is then checked: a nearest same-named name of another type is an error at the call, not a skip.
Opened fields are never sources.
Names bound at more than one type in a section (the TDNR idiom) are not fillable.

### dyn-6 (minor; underspecified) — whether top-level and imported definitions are sources

"Any name lexically in scope at the use" (§3.2) is followed by a list that omits module-level definitions and imported names, but a constant such as `` `the commencement date` `` is lexically in scope at every use.
If such names are sources, an `IMPORT` that brings in a same-named, same-typed constant flips a fill from `TYPICALLY` to the import, silently.
If they are not, the rule needs the sentence that says so, and a reader has two kinds of "name in scope".
Today a section `GIVEN` is also "visible upward and sideways whenever it is the only candidate" (`section-given.md:90-92`); the proposal does not say whether a sibling section's input is "in scope" for filling.

### dyn-7 (minor here; reported for the other reviewers) — layer 1 is rejected alternatives 2 and 9, and their witness still stands

"A `GIVEN` under a section heading is shorthand for writing that `GIVEN` on every value definition in the section and its subsections" (§3.1) is §-subtree scoping, and "the only ways a rule gains an input are its own `GIVEN` and its section's `GIVEN`" (§3.2) is Coq `Section`/`Variable` exactly.
`PROPS-REDTEAM-2026-09-03.md` §5 items 2 and 9 rejected both on a corpus witness: declarations placed in a sibling section and consumed elsewhere.
One of the cited files is still in that shape: `jl4/examples/legal/british-citizen-act.l4:3-9` declares six inputs under `§§ Assumptions`, and the rules that read them are under `§§ Improved Readability Version` and later siblings (line 13 onward).
Under factoring those rules have no such input, and under "no upward inference" they do not acquire one: a check error, so loud, and outside my angle, but the proposal should meet the witness.

## 4. The L4-specific defence, tested against the corpus

The defence is that "in L4 a shared name is usually a shared referent" (§5).

**What I measured, and its limits.**
`dyn/scan2.py` is a regular-expression scanner, not the parser.
It reads every `.l4` under `jl4/examples/legal` and `jl4/examples/canon` outside `tests/` (69 files; `legal/` alone has 9 `.l4` files, one of them under `tests/` and so skipped, the encodings now being in the canon mirror), finds 1,567 definitions with a column-1 `GIVEN`, and matches 1,376 call sites with 1,805 argument slots by the callee's head pattern.
It matches a call only against callees defined in the same file, so calls across `IMPORT` are not counted.
It misses calls whose head spans lines and folds the second parameter of a one-line `GIVEN a IS A T, b IS A U` into the first one's type, so the counts are lower bounds on the sites, not a census.

**The defence mostly holds for calls as they are written today.**
In 1,174 slots the caller has a `GIVEN` of the callee's parameter name at the same type; in 1,157 of them (98.6%) the argument written is that very name.
Of the 17 that differ, 11 are self-recursion (`dyn-4`) and 6 are deliberate variation:
`dbs-womans-world.l4:626` (the same rule evaluated with a flag TRUE and FALSE, a hypothetical), `sg-isa.l4:225` and `:247` (a transformed `people`, a divided `portion`), `regcf-wizard.l4:93` (`n MODULO 1000`), `probate-administration-act.l4:5267` (a named fixture).
I looked for crossed roles in the 19 definitions that take two inputs of one record type (`` `the intestate` `` and `` `the claimant` `` at `intestate-succession-act.l4:1520-1549`, `` `the first person` `` and `` `the second person` `` at `guardianship-of-infants-act.l4:1355`, `p q` at `probate-administration-act.l4:1393`) and found none: every caller passes its own same-named value or a differently named one.
So I did not find, in the corpus as written, a same-named, same-typed input that a caller holds and a callee means differently, outside recursion and hypotheticals.
On this evidence the proposal's claim survives as a statement about how often a fill would be right.

**Why that does not settle it.**

1. The measurement is of a corpus in which every argument had to be written.
   It shows how often an author who is forced to choose picks the same name; it cannot show what authors and models write once omission is legal and a wrong omission is not an error.
   Every one of the 17 differing slots is a place where the omitted form checks and answers wrongly.
2. The presumption of consistent expression is about the instrument's defined terms.
   The corpus also has the drafter's anaphora, and anaphora change referent from provision to provision by design.
   `person IS A Person` in `guardianship-of-infants-act.l4` is the candidate parent at `:1394` and `:1402` ("the person is the father of the infant") and the possible infant at `:163` ("the person is an infant on the date in question").
   `` `the person` IS A Person `` in `intestate-succession-act.l4` is an input of 11 rules: a claimant who must survive the intestate (`:794`), a child whose status is in question (`:2119`), a guardian (`:2319`).
   `p IS A Person` in `probate-administration-act.l4` is an input of 22 rules.
   These are not yet in caller-and-callee relation with a different referent, which is why the count above is clean; they are the stock from which the first such call will be written.
3. A rate of 98.6% right is the wrong comfort for a language whose outputs are legal answers.
   The proposal's own framing is that a wrong fill is silent; the measured base rate of deliberate difference, 17 in 1,174, is the expected rate of silently wrong fills if those sites were written by omission.

## 5. Which mitigations close which holes

| mitigation                                                          | dyn-1 merge | dyn-2 rename           | dyn-3 default      | dyn-4 recursion | dyn-5 type           | verdict                                                                                                                                        |
| ------------------------------------------------------------------- | ----------- | ---------------------- | ------------------ | --------------- | -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| name and type (F3)                                                  | no          | no                     | no                 | no              | makes one case worse | not a mitigation for same-typed coincidences, which are the normal case                                                                        |
| IDE inlay, hover, trace line                                        | no          | reader in IDE only     | reader in IDE only | no              | no                   | necessary, not sufficient; absent from diffs, the CLI and text review                                                                          |
| warn on local or binder source                                      | no          | partly                 | no                 | no              | no                   | fires on §3.5's intended idiom; will be disabled                                                                                               |
| warn on shadowing of a same-typed farther name                      | no          | before the rename only | no                 | no              | no                   | must be an error to count, and then it is the earmuff rule                                                                                     |
| a sigil at the use                                                  | yes         | yes                    | yes                | yes             | yes                  | closes M3 and M4; it is the written pun, and it is cheap                                                                                       |
| a declaration-site marker on the sink only (Scala's `using`)        | no          | no                     | no                 | partly          | no                   | L4 already has it: the section `GIVEN` is the marker. Scala's safety comes from marking the **source** too (`given`) and from matching by type |
| sources restricted to declarations of the same binder (by `Unique`) | yes         | yes                    | yes for renames    | yes             | yes                  | the one that removes the mechanism instead of reporting on it                                                                                  |
| a fills golden (every fill, callee input and source line, per file) | shows it    | shows it               | shows it           | shows it        | shows it             | turns a silent change into a diff in a reviewed file; cheap; worth having under any fork                                                       |

## 6. The design I would accept

1. **Layer 1 as proposed**, subject to `dyn-7`: the input is in the checked type and crosses `IMPORT`.
   This is the part that answers M1 and callee-side M2, and it is the part that removes the #1115 family.
2. **Layer 2 fills by identity, not by spelling.**
   A call is filled automatically only where the caller's input and the callee's input come from the same section declaration (the same heading's binder or an ancestor's).
   That is every call between rules of one section and its subsections, which is the prop-drilling case of §3.4, and it is alpha-safe because there is one declaration to rename.
3. **Everything else is written, as a pun.**
   `` `is of age` WITH applicant `` passes the `applicant` in scope, whatever it is: an own `GIVEN`, a local, a binder, another section's input.
   One word per input, visible in a diff, loud on rename.
   The 195 of 312 cross-section calls of `PROPS-REDTEAM-2026-09-03.md` §2.3 would each carry one pun instead of nothing; that is the price, and it is the price OCaml, Rust and JavaScript settled on.
4. **No fallthrough from a failed pun to `TYPICALLY`**, and a nearest same-named name of the wrong type is an error.
5. **A fills golden** in `jl4-test`, so that any change in what fills what is a reviewed diff.
6. **F8 decided separately from filling.**
   Named-only calling is fine; it must not make ordinary inputs sinks.

If Meng rules F1 reopened anyway, the minimum I would ask for is: sources are `GIVEN`-declared names only (own and section), never locals, binders, opened fields or module-level names; two same-named, same-typed candidates in scope is an error that asks for a `WITH`; a self-recursive or mutually recursive call never fills an own (non-section) input; and the fills golden.
That version still has `dyn-1` and `dyn-3`.

## 7. Per fork

| fork | recommendation                                                                                       | the one reason                                                                                                                                                                  |
| ---- | ---------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| F1   | Neither as written. Fill by declaration identity; anything else by a written pun `WITH x`.           | "R2 as ruled", on my reading, still merges two sections' inputs by spelling and changes `p1a.l4` from FALSE to TRUE (`dyn-1`); "reopened" gives up alpha-equivalence (`dyn-2`). |
| F2   | Section inputs only. No marker now.                                                                  | With the pun, a rule's own input needs no implicit sink: the call says `WITH x`.                                                                                                |
| F3   | Name selects, type is checked; a mismatch is an error, not a skip.                                   | "Name and type" turns #956's loud type error into a silent default (`dyn-5`).                                                                                                   |
| F4   | No view from this angle, except: do not make an unread input optional by giving it a silent default. | A silent default is the mechanism of `dyn-3`.                                                                                                                                   |
| F5   | Keep R2's error.                                                                                     | Idempotent restatement creates a second declaration of one input, which reintroduces half-renames (`dyn-3`).                                                                    |
| F6   | A rule used as a value fills only identity-matched section inputs; nothing else.                     | A bare reference that silently closes over a local is the funarg shape, statically.                                                                                             |
| F7   | A name in scope beats `TYPICALLY` only for an identity fill or a written pun.                        | Otherwise a library adding a defaulted input captures importers' names (`dyn-3`).                                                                                               |
| F8   | Named-only calling may be adopted; named-only filling must not follow from it.                       | Recursion makes a forgotten argument unreportable (`dyn-4`), and none of the cited named-argument languages fills.                                                              |

Rulings this would touch: R2 (kept in spirit, restated as identity, plus the pun as its explicit supply); R3 (kept, and made true at calls as well as declarations); R1 (the pun is a named supply, so "entirely positional or entirely named" needs a sentence on it); the `check/ambiguous-root-binders` refusal (kept: it still has two inputs to refuse, because the call no longer merges them).

## 8. What I tried that the proposal survived

- **Laziness and closures (M1).**
  I looked for a way a fill could depend on when a thunk is forced.
  There is none on the proposal's rules: "the filled argument is written into the elaborated call" (§3.2), so the value is an ordinary argument.
  The witness of rejected item 1 does not apply.
- **Capture of a callee's private names.**
  Not possible: the callee's body is checked against its own signature, and only declared inputs are sinks.
  The classic downward-funarg capture (a caller's local changing a callee's free variable) does not arise; what arises is its mirror image, a caller's local being taken as an argument.
- **Typo becomes a request parameter** (rejected item 6).
  Survives: "a use that cannot be filled is an error at the use" and "no upward inference" (§3.2).
  The residue is `dyn-3`: a typo at a source whose sink has a default is not an error.
- **Two parties of one type.**
  `GIVEN buyer IS A Person, seller IS A Person` calling a rule whose input is `person`: no `person` in scope, so an error asking for `WITH`, which is loud and right.
  The hazard needs a third name spelled `person` in scope, which is `dyn-2`.
- **The corpus claim.**
  See §4: 1,157 of 1,174 same-named slots pass the same name, and I found no crossed roles.
- **Scala's ambiguity failures.**
  By-name matching has no analogue of Scala 2's ambiguous-implicit and divergence errors; nearest-binding-wins is deterministic.
  The cost is that it is deterministic about the wrong thing when names coincide.
