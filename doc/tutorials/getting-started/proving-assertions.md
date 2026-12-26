# Prove an assertion for every input

A test checks a rule only against set inputs.
A proof checks it at every input there is.
L4 can turn some of your `#ASSERT` lines from tests into proofs, and when one is false, it shows you an input where it fails.

**Before you start:** [Test your rules](testing-your-rules.md), which introduces `#ASSERT`, and [ASSUME](../../reference/types/ASSUME.md).

**Complete example:** [refund-example.l4](refund-example.l4)

---

## Finding the right solution

Suppose a rule says a refund is never more than the price paid, and you write that down as an `#ASSERT`.
If the assertion names a particular price, it checks that price, and tells you nothing about the others.
The mistakes that matter are the ones at an input nobody wrote down: a boundary, a zero, a combination of two conditions that each looked harmless.

So write the assertion about _any_ price, by making the price an `ASSUME`.
An `ASSUME` gives a name and a type to a fact whose value is not given: here, the price paid, whatever it is.
Take the file `refund-example.l4`:

```l4
-- refund-example.l4
-- A refund of nine tenths of the price paid.

ASSUME `the price paid` IS A NUMBER

GIVEN price IS A NUMBER
GIVETH A NUMBER
`refund for` price MEANS price TIMES 0.9
```

and add this line at the end of your copy:

```l4
#ASSERT `refund for` `the price paid` AT MOST `the price paid`
```

The evaluator cannot decide that assertion, because it has no price to compute with: it says "assertion could not be evaluated".
A proof can decide it, because it does not compute with one price: it asks whether _any_ price makes the assertion false.

---

## In the editor

In VS Code, hover the `#ASSERT`:

```text
❌ assertion is refuted

Counterexample: `the price paid` = -1

The evaluator agrees: the assertion is FALSE there
```

A negative price gets a refund larger than itself.
Whether that matters is a question about the rule, and that is what the counterexample is for.
If a price is never negative, say so in the assertion:

```l4
#ASSERT `the price paid` AT LEAST 0 IMPLIES `refund for` `the price paid` AT MOST `the price paid`
```

and hover that one:

```text
✅ assertion is proved

No value of what it reads makes it FALSE or makes it RAISE; the evaluator agreed at 15 points, 10 of them where its premises hold.
```

The hover checks only the assertion under the pointer, and only when you hover.

**Keep the verdict in view:** click **Track result** above the `#ASSERT`, and open the **Inspector** tab in the **L4** sidebar.
The verdict appears below the evaluator's "assertion could not be evaluated".
It is checked again a moment after you stop typing, while the Inspector is on screen, and only if your edit changed the assertion or what it reads.

You can also ask Legalese AI to prove the assertions in a file: see [Run the checks](running-checks.md).

---

## Verdicts

| The editor shows                                                 | Meaning                                                                                                                                       |
| ---------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| ✅ assertion is proved                                           | No value of what the assertion reads makes it false, or makes it raise an error.                                                              |
| ⚠️ assertion is proved, but only because its premises never hold | No input meets the conditions before its `IMPLIES`, so it says nothing about any case.                                                        |
| ❌ assertion is refuted                                          | At the values shown, it is false, or raises an error (a division by zero, say). An assertion that crashes for some input does not hold there. |
| ❔ assertion is undecided                                        | No verdict, with the reason: usually something proofs cannot reason about (see [Limits](#limits)), or the solver ran out of time.             |
| ⚠️ assertion is undecided, and "a bug in l4 prove"               | The prover and L4's evaluator disagree, so it gives no verdict it cannot stand behind. See below.                                             |

An `#ASSERT` that the evaluator can decide is not proved: it shows its answer as usual, and the hover adds nothing.
That is so of one that reads no section `GIVEN` and no `ASSUME`, and of one that reads a section `GIVEN` with a default (`TYPICALLY`), which is decided at the default.
`TYPICALLY` is deprecated, to be removed; see [Defaults without `TYPICALLY`](../../reference/types/defaults-without-typically.md).

**When the prover and the evaluator disagree,** it is a fault in the prover, not in your rules, except in the one case under [Limits](#limits) where the solver reads a record whole.
Do not rely on that assertion either way.
The verdict says where the two disagree; evaluating the rule at those values shows which side is right.
Then report it, with the file, at [legalese/l4-ide](https://github.com/legalese/l4-ide/issues), unless it is that case under Limits.
The other assertions in the file keep their verdicts.

---

## Solvers and checks

L4 writes "the assertion is false" as a logical formula and gives it to an **SMT solver** ("satisfiability modulo theories"): a program that, given a formula over numbers, true-or-false values and records, either finds values that make it true or establishes that none exist.
If the solver finds none, the assertion holds everywhere: it is proved.
If it finds some, they are a **counterexample**: the assertion is refuted.

The solver is [z3](https://github.com/Z3Prover/z3), a free solver from Microsoft Research, which comes with the VS Code extension.
Where z3 gives no answer, [cvc5](https://cvc5.github.io/), another free solver, is asked too, if you have it.
No solver settles every question, and these two are good at different ones.

### Checks on every answer

Turning your rules into a formula is a translation, and a translation can be wrong.
So L4 does not take the solver's word for anything:

- A **counterexample** is run back through the ordinary L4 evaluator, with the solver's values filled in.
  It counts as refuted only if the evaluator agrees the assertion fails there.
- A **proof** is spot-checked: the evaluator is run at up to 64 sample points, and must say TRUE at each.
  This catches a translation that proves too much.

Both checks apply to every answer, whichever solver gave it.

Where no solver settles an assertion, L4 tries the sample points below by itself.
If the assertion fails at one of them it is refuted, and the report says that the counterexample was found by trying values, not by a solver.

### The spot check

The sample points are chosen where mistakes are most likely:

- **Numbers:** zero, a half, and the numbers your rule writes, with the whole numbers and halves either side of each and the points between them.
- **True-or-false values:** both.
- **Choices:** every option, as far as the points allow.
- **Two inputs of the same type:** equal at some point and different at another.
- **Records:** combinations of their fields' values, chosen the same way.

The points are the same on every run.

64 points cannot try everything.
With many inputs, a choice of many options, or records nested deep, some values and combinations are not tried, and a very large record is checked at fewer points; the verdict says when the check stopped early, and names any option that no point used.
A rule that is wrong only at a value the check did not try can still pass it: the spot check catches a wrong translation, and it is the solver's answer that proves.

### Two solvers

z3 is asked first.
cvc5, if you have it, is asked only about an assertion z3 gave no answer to: z3 ran out of time, crashed, ran out of memory, or said itself that it does not know.
When cvc5 settles one, the verdict says so and gives z3's reason; when neither does, and a trial of values does not refute it, the assertion is undecided, with both reasons.
cvc5 is a second chance, not a second opinion: it is not asked to confirm what z3 proved or refuted.

To use cvc5, install it from [its releases page](https://github.com/cvc5/cvc5/releases), which publishes ready-built programs for Linux, macOS and Windows, and put it on your `PATH` or set `CVC5_EXE` to it.

A third solver, [Axeyum](../../concepts/reviewing/proving-assertions.md#axeyum-in-vs-code), is an experiment, and is asked only if you choose it.

z3 is given 2048 MB of memory.
An assertion that needs more is undecided, with "the solver ran out of memory" as the reason, unless cvc5 answers it or a trial of values refutes it.

### Time limits

In the editor, there are about two seconds in all for a hover, and five for a tracked assertion.
The solver has half of that; the rest is for the evaluator's check of its answer, or, where it has none, for a trial of values and for asking the question in parts.
Where the time runs out, the verdict says so, and what there was no time for.
The command line gives each step ten seconds, and can give more (below).

---

## Limits

These are stated here because you would otherwise find them out from a wrong conclusion.

- **What is in range.** True-or-false values, numbers (exactly, as fractions, never rounded), records and choices (`DECLARE … HAS` and `IS ONE OF`), `MAYBE`, dates (a day, a month and a year, in any year: see [Proving assertions](../../concepts/reviewing/proving-assertions.md)), `IF`, `BRANCH`, `CONSIDER`, the arithmetic and comparison operators, `MODULO`, `ROUND`, `FLOOR` and `CEILING` (all exact, with L4's own rounding: `ROUND` rounds a half to the even neighbour), local `WHERE` / `LET` names, and calls to other rules, in this file or one it imports, which are followed all the way down.
  Types of your own that take a parameter (`DECLARE Pair a b HAS …`) are in range too, at each instance the file uses.
- **What is refused,** as undecided, "out of fragment": text (`STRING`), the clock (`TODAY`) and the types `TIME` and `DATETIME`, lists, rules that call themselves, functions passed as values, local definitions with parameters, `SQRT`, `LN` and the other functions with irrational results, and obligations, permissions and the rest of the regulative layer.
- **A `REFUSE`.** `l4 prove` reads a `REFUSE` that an assertion reaches as a point where it is not decided, never as a counterexample: an assertion that reaches one is undecided, with the values and the rule's own sentence, unless its premises keep it away (see [Proving assertions](../../concepts/reviewing/proving-assertions.md)).
- **Only assertions.** It proves what you asserted.
  It does not, on its own, look for divisions that can divide by zero or `CONSIDER`s that miss a case anywhere else in the file.
- **Only this file's `ASSUME`s.** An assertion that reads an `ASSUME` declared in an imported file is undecided, because its counterexample could not be checked against the evaluator.
- **Only this file's assertions.** The `#ASSERT`s of imported files are not attempted, and neither are `#ASSERT REFUSED` lines.
- **Rules from other files are followed but not pre-checked.** A safety check that runs before the solver (for side effects, refusals, recursion and the like) sees only the file you are in; when a proof relies on rules from an imported file, the verdict names them.
- **A counterexample that needs an irrational number** (for `x TIMES x EQUALS 2`, say) cannot be given as an L4 value, so the assertion is undecided ("model value not a rational"), even though it is refutable.
- **Arithmetic that multiplies two unknowns together** is harder for any solver; z3 often still decides it, cvc5 sometimes decides what z3 cannot, and when neither does the assertion is usually undecided, with that reason.
  When z3 finds a counterexample that cannot be written as an L4 number (above), cvc5 is not asked for another.
- **The solver takes a record's definedness as a whole, where L4 reads only the fields it needs.**
  L4 looks only at the parts of a record that an assertion uses.
  Where a record is built by one constructor right where a field is read, compared with `EQUALS` or matched by a `CONSIDER`, the prover does the same.
  Where it is not, the record is treated as raising if any part of it would, even where L4 would never look at that part.
  That is so for a record passed to another rule, returned by one, or held in a field of another record, and also for a record built inside the assertion by an `IF`, `BRANCH` or `CONSIDER` and read only in part.
  Every counterexample is run through the evaluator, and the difference shows there.
  If the evaluator still says the assertion fails, it is refuted, with a note that the solver counted it as raising an error.
  If the evaluator says the assertion holds, the prover and the evaluator disagree.
  Where the solver counted the assertion as undefined, the verdict says so; if a record is read whole there, this is the disagreement the [verdicts](#verdicts) mean.
  Either way it can cost you a verdict but cannot give you a wrong one.
- **A type that contains itself with no other form** (a record whose only way to be built is from another of itself, even as a field of another type) is undecided, and the solver is not asked: the solver cannot represent such a type, so the prover does not try.
  L4 can build a value of such a type, lazily, so it is not a type without values, and a choice that has one in an arm is refused as a whole, though its other options could have been proved over.
- **A proof about a recursive type covers its finite values.**
  L4 can also build a value that refers to itself (`DECIDE ring IS Link 1 ring`, for a `Link` that holds the rest of the chain), and a proof does not cover it.
- **A question that is too large** is undecided, with "too large to send to a solver" as the reason.
  This is a backstop for a question whose full text would be enormous.
  What reaches it is a `CONSIDER` whose subject is itself a `CONSIDER`, written inline eight deep (six do not): each arm reads its subject again, and a subject written inline is written out each time.
  A chain of `WHERE` or `LET` names, each built from the one before and used more than once, `ROUND`s inside `ROUND`s, calls of a rule inside calls of it, and the comparison with `EQUALS` of two records that nest many levels deep and that rules return, are each written down once or in one step, and do not reach it.
- **A record nested very deep** is undecided: if the smallest value of its type has more than half a million parts (two fields at each of twenty levels, say), the evaluator cannot be asked to check a proof over it, so the proof is not given.
- **What the evaluator says at a counterexample is shown as it is.** Where it raises, the verdict carries its message, which can name things you did not write: a field read on the wrong kind of a choice is reported as a `CONSIDER` with no branch for a value written as an internal reference (`square OF &119@rules.l4`), and the advice to add a `WHEN` branch is about a `CONSIDER` your rule does not contain.

---

## Command line

`l4 prove` checks every assertion in a file at once, and suits scripts and CI.
The `l4` that the VS Code extension installs comes with z3.
Otherwise, install z3 (`brew install z3`, `apt install z3`, or a release from the z3 repository).
Then:

```bash
l4 prove refund-example.l4
```

`l4 prove` looks for z3 in three places, in this order, and never in the current folder:

1. `Z3_EXE`, if you set that variable.
2. The z3 that comes with `l4`, in the same folder (if `l4` is a link, the folder of the file it links to).
3. `z3` on your `PATH`.

If it finds none, it stops and says so (`l4 prove: no SMT solver found: set Z3_EXE or put z3 on PATH`), and exits with status 1: it never reports success without having asked.
A `CVC5_EXE` you set is taken as an instruction too: if it names a file that does not exist, `l4 prove` stops with status 1, even when z3 would have answered everything.
A cvc5 that is there but cannot be run is treated as absent, and the last line of the report says why.

Here is the report for `refund-example.l4` with both assertions above added, each after a blank line:

```
l4 prove: refund-example.l4
  refuted  refund-example.l4:10:1-63  #ASSERT (`refund for` OF `the price paid`) AT MOST `the price paid`
      counterexample: the price paid = -1
      the evaluator agrees: the assertion is FALSE there
  proved   refund-example.l4:12:1-99  #ASSERT (`the price paid` AT LEAST 0) IMPLIES ((`refund for` OF `the price paid`) AT MOST `the price paid`)  (the evaluator agreed at 15 sample points, 10 of them where the premises hold)
coverage: 2 #ASSERT: 0 decided by evaluation, not re-proved; 2 obligations: 1 proved, 1 refuted, 0 unknown
not attempted: well-definedness obligations that no #ASSERT asks for; #ASSERTs in imported files
solver: Z3 version 4.15.4 - 64 bit
```

Each `#ASSERT` gets one line, with its file, line and columns, and the assertion as L4 reads it, with each call written with `OF` and brackets that show what goes with what; any detail is indented below it.
The verdicts are `proved`, `refuted`, `unknown` (undecided) and `ENCODING DEFECT` (the prover and the evaluator disagree).
A proof of an `IMPLIES` whose premises no input meets says so in its brackets (`vacuous: …`), and `--json` gives it the verdict `vacuous`.
Only an `#ASSERT` the evaluator could not decide is sent to the solver.
One it could decide, because it reads no section `GIVEN` and no `ASSUME`, or because its answer does not depend on them, such as `TRUE OR x EQUALS 1`, is listed as `decided`, with the evaluator's answer below it.
The last lines count the assertions and each verdict, say what was not attempted, including any rules from imported files that a proof followed without the safety check, and give the version of each solver that was asked.

### Options

- `--timeout N`: the seconds each solver gets for each assertion: a whole number from 1 to 86400, 10 if you leave it out.
- `--max-memory-mb MB`: the memory the evaluator may use for one `#EVAL`, `#ASSERT` or sample point, 2048 if you leave it out, or `none` for no limit.
  An `#ASSERT` that needs more, as one can whose rule calls itself without end, is `unknown`, and its row says how to allow more; the other assertions are answered.
- `--eval-timeout SECONDS` and `--max-eval-memory-mb MB`: limits on each run of the evaluator, none unless you give them; a run that goes past either stops there, with status 1.
- `--solver z3`, `--solver cvc5`, or both in the order you want: which solvers are asked.
- `--json`: one JSON object a line, one for each `#ASSERT`, with its verdict, the solver's values and the number of sample points at which the evaluator agreed with a proof.

Without cvc5, an assertion z3 gave no answer to is `unknown`, unless a trial of values refutes it, and a last line of the report says how many were not retried, so you know that installing cvc5 might help.
`l4 prove --help` lists every option.

### Exit status

| status | meaning                                                                                                                                                                                                                                                            |
| ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 0      | nothing was refuted, unknown or in defect: every assertion sent to the solver was proved, and every one the evaluator decided came out TRUE or was a `REFUSE`, the rule's own answer, on which `l4 run` also exits 0                                               |
| 1      | the file, or a file it imports, did not check, an option was wrong, z3 or a solver named with `--solver` could not be found or run, `Z3_EXE` or `CVC5_EXE` names a file that does not exist, or an evaluation went past `--eval-timeout` or `--max-eval-memory-mb` |
| 2      | at least one assertion was refuted, or the evaluator itself found one FALSE or saw it raise                                                                                                                                                                        |
| 3      | at least one assertion is unknown, and none of the above                                                                                                                                                                                                           |
| 4      | an encoding defect (outranks 2 and 3, but not 1: a run stopped at an evaluation limit exits 1)                                                                                                                                                                     |

So `l4 prove rules.l4 && l4 deploy rules.l4` stops at an assertion that is refuted, unknown or in defect.

### Formulas for the solver

`l4 prove FILE --emit-smt DIR` writes the formula for each assertion to `DIR`, one `.smt2` file each, and stops without running a solver.
Each file is named after the source file and the assertion's line and column (`refund-example-10-1.smt2`), with a second file, ending `-premises.smt2`, for whether the premises of an `IMPLIES` can hold; each starts with a comment naming the assertion's position, and is the same text, byte for byte, that `l4 prove` gives each solver when it does run one, so any other solver can be given exactly the same question.
Attach it when you report a disagreement between the prover and the evaluator.
The name carries only the file's base name, so give each source file its own `DIR`: a second run over another `refund-example.l4` would overwrite the first run's files.
Within one run, two formulas that would land on one name stop the run with an error and write neither.
The files are standard SMT-LIB2, the solvers' common text format; every name from your file is prefixed (`|l4_the price paid|`), so none can collide with a name the solver reserves for itself, such as `pi`.

---

## Next steps

- [Run the checks](running-checks.md): prove, and the other checks, from Legalese AI, the editor or the command line.
- [Test your rules](testing-your-rules.md): `#EVAL`, `#ASSERT` and `#TRACE`, which check a rule at the inputs you give it.
- [ASSUME](../../reference/types/ASSUME.md): facts whose value is supplied from outside.
- [Using the l4 CLI](l4-cli.md): the other subcommands.
