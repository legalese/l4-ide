# Catala

## What Catala is

[Catala](https://catala-lang.org) is a programming language built specifically for writing down
law. It comes out of programming-languages research, and it makes two commitments that no
general-purpose language makes.

The first is **literate**. A Catala program interleaves the text of the statute with the code that
formalises it: you read the article, then immediately the rule derived from it. The document is
simultaneously the legal source and the executable artifact, which is what makes it reviewable by
a lawyer who does not read code.

The second is **defaults and exceptions**. Legislation is not written as a decision procedure; it
is written as a general rule, followed by provisos that override it, followed sometimes by
exceptions to the provisos. Catala's semantics is built around exactly that shape, so a proviso is
expressed _as_ an exception to a rule rather than being flattened by hand into a nest of
conditionals. Catala can then check, mechanically, that no two exceptions can fire at once.

Catala compiles to ordinary languages (OCaml, Python and others) and has been used to reimplement
parts of real tax and benefit law.

## Why compile L4 to it

L4 and Catala are close cousins solving the same problem, which makes the export unusually
high-fidelity — and unusually useful as a cross-check.

- **You get a document a lawyer can review.** The emitted module weaves your `§` headings, inert
  scaffolding and `@ref` citations into the Catala source as law text, so the statute and the
  formalisation sit side by side on the page.
- **Provisos stay provisos.** An L4 `UNLESS` becomes a Catala exception ladder rather than being
  compiled away, so the structure a drafter would recognise survives into the target.
- **You get machine-checked agreement between two separately written evaluators.** This is the real
  prize. The generated module carries test scopes whose expected values were computed by **L4's**
  evaluator; running Catala's own `clerk test` then checks Catala's answers against them. Two
  evaluators written separately agreeing on the same rules is stronger evidence than either being
  self-consistent. The limits: Catala evaluates the module _we_ generate, so a bug in the
  generation shows up, and so does a bug in either evaluator, but a misreading of your L4 shared by
  the generator and L4's own evaluator would not. The pull-request checks
  run it for you only when a change touches the Catala exporter, its tests, its examples or the
  checking script: that job installs Catala and fails if Catala rejects a golden. A change that
  touches only other Haskell files runs the job without Catala, and it skips. To run the check on
  your own machine, install Catala and run `node etc/validate-catala.mjs`.
- **Catala's prover can inspect the ladder.** `catala proof` verifies that no two rungs of an
  exception ladder can fire simultaneously.
- **Every exception ladder is checked against L4 on the scope you ship.** Rewriting an `UNLESS`
  or a `BRANCH` as a ladder is a change of shape, so each ladder carries a _witness gate_: test
  scopes that call the emitted scope at concrete inputs and expect the value L4 computed there.
  The inputs come from a fixed set of candidates, listed below under [The inputs a gate tries](#the-inputs-a-gate-tries).
  The conditions are the separate yes-or-no questions inside the ladder's rungs, so `a OR b` is two of them, not one, and a question that appears in two rungs counts once; a call to another rule counts as one question, though the numbers in its body are among the candidates.
  Every combination of those questions that some candidate produces is tested at up to eight of the candidates that produce it, so an inequality is tested exactly at its threshold as well as either side of it, and an edit that drops `b` from `a OR b` changes a tested answer.
  An edit to the shipped rule that changes its answer at any of those inputs fails `clerk test`;
  that includes changing `>` to `>=` on a threshold the rule compares with. An edit that changes the
  answer only at inputs outside the candidate set is not caught.
  Beyond twelve such questions, or where a question raises an error at an input that an earlier
  question of its rung already decides (`x ≠ 0 AND 10 / x > 2` at zero), the gate takes each rung
  as one question instead, and the emitted file says so and says why.
  Where a question raises an error at a candidate at which an earlier rung has already given L4's answer, the candidate is left out, which loses nothing if another candidate, at which every question is true or false, agrees with it on the questions L4 reaches there: those of each rung up to the one that gives the answer.
  If none does, the gate takes each rung as one question instead, checked the same way: in a rule whose first rung is `n EQUALS 0 OR n EQUALS 100` and whose second divides by `n` through another rule, only zero makes `n EQUALS 0` hold, but a hundred makes the first rung hold as zero does, so the gate is built at rung level, and the emitted file says so.
  Where the rungs lose that candidate too, no gate is built, and the rule is emitted in the plain boolean rendering instead of the ladder, as it is whenever a question after the first divides, takes a modulo or builds a date in its own text: stderr says why.
  Only the candidates are checked this way: an input outside them at which a question raises is not seen, so a combination it would realise can still be wrongly proved impossible and go untested.
  The check has a bound of its own in the export, 100000 steps for each evaluation, with a first try under 1000 steps and a count of 8 evaluations of the check that take more than that.
  Where it goes over the bound, or the count is spent, the gate is built at rung level where the rungs pass, and no gate is built where they fail too, and then the rule keeps the exhaustive grid, or the boolean rendering past 8 conditions, and stderr says why.
  An SMT solver, [z3](https://github.com/Z3Prover/z3), is used only to show that the remaining
  combinations are impossible (a higher income band without the lower one, say), and to find a
  witness when no candidate produces a combination; the file says so when it does. Unless a
  witness had to come from the solver, the emitted file does not depend on which solver is
  installed.
  `l4 coverage FILE` prints the same combinations, the inputs found for them and the ones proved
  impossible, for any rule, without Catala: see [Which combinations a rule has been tried
  on](../concepts/reviewing/coverage.md).

### The inputs a gate tries

Every input is tried at the same candidates as any other input of its kind:

- a number at zero, at each number the conditions mention and each number in the rules they call, and at one either side of each;
- a true-or-false input at both values;
- a choice at every option, with the fields of an option or a record at the candidates of their own kinds, two levels deep.

The gate tries every combination of those, up to 4,096 of them (past that, 4,096 spread across them), the first input changing fastest, and keeps the first eight that produce each combination of the questions.
If some input's kind has no value two levels deep, such as a record whose field is a record whose field is a record with fields of its own, there are no candidates at all, and every witness comes from the solver.

## The command

```
l4 export catala FILE
```

Compiles the constitutive subset of `FILE` to a literate Catala module, printed to standard output.

| Flag             | Effect                                                                                              |
| ---------------- | --------------------------------------------------------------------------------------------------- |
| `--output FILE`  | write the generated `.catala_en` to `FILE` instead of stdout                                        |
| `--boolean-only` | emit only the plain boolean rendering — no exception ladders, no witness gates or equivalence grids |

If z3 is not installed (it is found through `Z3_EXE`, then in the folder that holds `l4`, following a link to `l4`, then `PATH`), a ladder whose conditions have any impossible combination cannot be gated.
It then keeps the older check, an exhaustive grid that re-runs a freshly built copy of the ladder over every combination of its conditions; that grid does not look at the rule you ship, and it stops at eight conditions, past which the rule is emitted in the plain boolean rendering instead.
The command says which ladders fell back, and why, on standard error.
z3 has 2048 MB of memory, or as many megabytes as `Z3_MEMORY_MB` says; if that is not a whole number from 1 to 1048576, the command stops with status 1 and writes no program.
Ladders with more than twelve conditions are not gated either.
Executing any of these checks needs Catala itself (`clerk test`); `l4 export catala` only writes them.

One sharp edge worth knowing before it bites: Catala takes a module's name from the **output
file's** basename, capitalised — not CamelCased. A file named `flat-tax.catala_en` therefore
cannot host any module at all, so `l4 export catala --output` rejects a basename that could not be a legal
Catala module name rather than writing a file the toolchain would refuse.

## What it consumes

The **constitutive subset** — the definitional layer of L4. `WHERE` bindings become `let … in`,
`CONSIDER` over an enumeration becomes a `match`, `UNLESS` provisos become exception ladders, and
`TYPICALLY` (deprecated, to be removed: see [Defaults without `TYPICALLY`](../reference/types/defaults-without-typically.md)) on a rule's own `GIVEN` or on a section `GIVEN` becomes a Catala `context` variable
carrying an in-scope default: a Catala caller may leave the variable out and get the default, or
supply it and override it. A `TYPICALLY` on an `ASSUME` the rule reads is only noted: the variable
stays a plain `input`, which a Catala caller must supply, and the notes block at the top of the
emitted module (printed on standard error too) says that the default was dropped. The export still
succeeds, because Catala has no fidelity report and so no `--fail-on` setting that could stop on it.

Two places have no Catala form: a `TYPICALLY` on a **record field**, and one on the field of a **sum
type's constructor** (`Circle HAS radius IS A NUMBER TYPICALLY 1`). A Catala structure's fields have no
defaults, and an enumeration case's `content` is a type and nothing more, so the field is emitted
without one, a caller builds the structure or the case with everything in it, and the notes block says
that the default was dropped.

A pleasant consequence of both backends taking the same subset: the OpenFisca examples compile to
Catala **unchanged**. The same L4 file feeds both bridges with no edits.

## What doesn't survive

Catala does not emit a fidelity report. Instead it **refuses**: where emitting something would make
the Catala assert what the L4 does not, the compiler stops. The examples directory keeps seven
sources specifically to pin those refusals.

The one systematic elision is that a value the rules never actually inspect — a `period` string
threaded through but never read, say — is dropped rather than modelled, since Catala's type system
has no place to put it.

### `@export` is all-or-nothing along a chain of calls

This is the limit most likely to surprise you, because it is about how your rules call each other
rather than about what they say.

A rule you mark `@export` is published as a Catala **scope** — a named, callable unit that Catala's
own tools (its interpreter, its JSON schema generator, its prover) can see. Every other rule the
export reaches is emitted as a private **top-level definition**, which those tools cannot see and
which is not meant to be published.

Catala allows a scope to be called only from inside another scope. So if rule A is exported, rule B
is not, and B calls A, there is nowhere valid for that call to go — and `l4 export catala` refuses:

```
l4 export catala: cannot compile these decisions to Catala:
  - in `the middle`: `Chain.the base` is @export'd, so it compiles to a Catala scope — and Catala
    allows a scope call only from inside another scope. This caller is not @export'd, so it
    compiles to a toplevel definition, and the call would land outside any scope (`catala
    typecheck` rejects that with "Scope calls are not allowed outside of a scope"). Mark this
    caller @export too — every rule along the chain has to be exported, not just the one being
    called — or inline `Chain.the base` here (R1, §8.1). (export-chain-broken.l4:28:22-39)
```

(That is one long line in a terminal; it is wrapped here to fit the page. The fixture it comes from
is `jl4/examples/catala/not-ok/export-chain-broken.l4`, so you can reproduce it exactly.)

The message names two remedies: mark the calling rule `@export` as well, or inline the **called**
rule into it, so there is no scope call left to place. A third works too and the message does not
mention it — fold the calling rule into _its_ caller, which removes the middle rule entirely.

It is genuinely the rule in the middle and not the number of exports — a module may export as many
rules as it likes; what it may not do is route a call between two exported rules through one that is
not.

The cost, when it bites, is that a rule you wanted to keep as a private helper has to be published
instead. That matters most when a `§` section carries a `GIVEN`, since every rule that reads such a
name has to be exported anyway — see
[section GIVEN](../reference/syntax/section-given.md) for that case worked through.

`jl4/examples/catala/export-chain.l4` is the shape done correctly; the two files named
`export-chain-*` under `jl4/examples/catala/not-ok/` are the two ways of getting it wrong, one of
them through a rule handed to `map` rather than called directly.

## Which Catala to check it with

`l4 export catala` does not need Catala installed.
You need Catala only to check the module it wrote, by running Catala's own `catala typecheck`, `catala proof` and `clerk test` over it.
`node etc/validate-catala.mjs` runs all three over the examples.

For that check, use Catala 1.3.0, released on 2026-09-30.
Do not use the 1.2.1 release.
The generated tests expect numbers written as exact fractions, so a quarter is `"1/4"`.
The 1.2.1 release writes a quarter as the decimal `0.25`, and it also crashes on a result that holds an enumerated value.
On 2026-10-30, over the 12 goldens of the branch that first made this check (there were 15 by 2026-12-02), `clerk test` failed 41 of 83 tests on the 1.2.1 release (GitHub Actions run 41010257517).
It passed all 83 on 1.3.0 (run 41034218632), and on upstream commit `fdf4ccd5`, a local build and not a CI run, which is the commit the goldens were first checked with and which reports itself as 1.2.1; 1.3.0 contains that commit.
`catala typecheck` and `catala proof` passed on all three.
The CI job `catala-validate` checks the goldens on 1.3.0 whenever a change touches them or the Catala code that writes them; on 2026-12-02 it passed all 15 goldens, 529 tests (run 46857485172).

To install it with opam, the OCaml package manager (run `opam init` first if you have not used opam before):

```
opam switch create catala 5.2.1
opam install --switch catala catala.1.3.0
opam pin add --switch catala catala-proof.1.3.0 https://github.com/CatalaLang/catala/archive/9534f81294282490720a690898dc86e5d9798d2c.tar.gz
```

The `catala-proof` plugin, which `catala proof` needs, is not in opam-repository (checked 2026-10-30), so it is pinned from the tarball of the commit that the tag `1.3.0` points at (`9534f812…`; the tag is a lightweight one, checked 2026-12-02), which is fetched by content and not by a tag that could move, as the CI job does.
The pin spells the version `1.3.0` so that the plugin's requirement of the same version of `catala` is met by the `catala` beside it.
That pin also installs the Z3 solver.
`etc/validate-catala.mjs` uses `CATALA_EXE` and `CLERK_EXE` if they are set, then a `catala` and a `clerk` on `PATH`, and otherwise finds a switch named `catala` by itself.

Two things about 1.3.0 matter if you write your own script around `clerk test` (measured on 2026-10-30; the notes in `etc/validate-catala.mjs` have the detail):

- Its summary has no `tests` row.
  It prints one row per backend, and the number of tests is on the `Interpreted` row.
  `etc/validate-catala.mjs` reads both that banner and the older one, and it fails when the number of tests `clerk` ran differs from the number the goldens declare.
- Its `clerk` stops with "Conflicting module name" when two files declare the same module, and it silently skips a directory whose name is another directory's name plus a dash and a suffix (`bands` and `bands-boolean-only`).
  The harness stages each golden in a numbered directory, and `bands-boolean-only.catala_en` declares `Bands_boolean_only`, because the test that pins it writes it with `-o bands_boolean_only.catala_en`.

## Where to look

- **Worked examples:** `jl4/examples/catala/`, with byte-for-byte goldens pinned by the test suite
  and a `not-ok/` directory of deliberate refusals.
- **Design and rulings:** `CATALA-EXPORT-SPEC.md` under `specs/`.
- **Evidence:** the goldens have been run through the real toolchain, Catala 1.3.0 (see "Which
  Catala to check it with" above) — `catala typecheck`, `catala proof`, and `clerk test` — via
  `etc/validate-catala.mjs`, which skips cleanly when no toolchain is installed.
