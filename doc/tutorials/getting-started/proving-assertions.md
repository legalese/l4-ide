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

No value of what it reads makes it FALSE or makes it RAISE; the evaluator agreed at 15 points.
```

The hover checks only the assertion under the pointer, and only when you hover.

**Keep the verdict in view:** click **Track result** above the `#ASSERT`, and open the **Inspector** tab in the **L4** sidebar.
The verdict appears below the evaluator's "assertion could not be evaluated".
It is checked again a moment after you stop typing, while the Inspector is on screen, and only if your edit changed the assertion or what it reads.

You can also ask Legalese AI to prove the assertions in a file: see [Run the checks](running-checks.md).

---

## Verdicts

| The editor shows                                   | Meaning                                                                                                                                       |
| -------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| ✅ assertion is proved                             | No value of what the assertion reads makes it false, or makes it raise an error.                                                              |
| ❌ assertion is refuted                            | At the values shown, it is false, or raises an error (a division by zero, say). An assertion that crashes for some input does not hold there. |
| ❔ assertion is proved in part                     | It holds within the limits named, such as a rule that calls itself up to 20 times. A value past them is shown (see [Limits](#limits)).        |
| ❔ assertion is undecided                          | No verdict, with every reason and what to change: something no solver can work out (see [Limits](#limits)), or no time left.                  |
| ⚠️ assertion is undecided, and "a bug in l4 prove" | The prover and L4's evaluator disagree, so it gives no verdict it cannot stand behind. See below.                                             |

An `#ASSERT` that reads no `ASSUME` is not proved: the evaluator already decides it, and shows its answer as usual.

**When the prover and the evaluator disagree,** it is a fault in the prover, not in your rules.
Do not rely on that assertion either way.
The verdict says where the two disagree; evaluating the rule at those values shows which side is right.
Then report it, with the file, at [legalese/l4-ide](https://github.com/legalese/l4-ide/issues).
The other assertions in the file keep their verdicts.

**When a proof says nothing about your rules,** a note under the verdict says so.
Either the condition before `IMPLIES` is never true, so the rest is never tested, or the assertion holds whatever the rules it calls answer.
Check that you wrote what you meant.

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
Where no solver has an answer, the evaluator still looks for a counterexample at the sample points, and shows it if there is one.

### The spot check

The sample points are chosen where mistakes are most likely:

- **Numbers:** zero, a half, and the numbers your rule writes, with the whole numbers and halves either side of each and the points between them.
- **True-or-false values:** both.
- **Dates:** the ones your rule writes, with the days either side of each, and a few at the edge of a month or year.
- **Text:** the ones your rule writes, and one it does not.
- **Choices, `MAYBE` and lists:** every option, as far as the points allow, an empty list included.
- **Two inputs of the same type:** equal at some point and different at another.
- **Records:** combinations of their fields' values, chosen the same way.

The points are the same on every run.

64 points cannot try everything.
With many inputs, a choice of many options, or records nested deep, some values and combinations are not tried, and a very large record is checked at fewer points; the verdict says when the check stopped early, and names any option that no point used.
A rule that is wrong only at a value the check did not try can still pass it: the spot check catches a wrong translation, and it is the solver's answer that proves.

### Two solvers

z3 is asked first.
cvc5, if you have it, is asked only about an assertion z3 gave no answer to: z3 ran out of time, crashed, ran out of memory, or said itself that it does not know.
When cvc5 settles one, the verdict says so and gives z3's reason; when neither does, the assertion is undecided, with both reasons.
cvc5 is a second chance, not a second opinion: it is not asked to confirm what z3 proved or refuted.

To use cvc5, install it from [its releases page](https://github.com/cvc5/cvc5/releases), which publishes ready-built programs for Linux, macOS and Windows, and put it on your `PATH` or set `CVC5_EXE` to it.

z3 may use up a lot of memory (set `Z3_MEMORY_MB` to another number of MB to change it).
An assertion that needs more is undecided, with "the solver ran out of memory" as the reason, unless cvc5 answers it.

### Time limits

In the editor, each solver gets two seconds for a hover and five for a tracked assertion.
The same limit applies to each run of the evaluator that checks an answer.
An assertion that takes longer is undecided; the command line can give it more time (below).

---

## Limits

- **What is followed:** true-or-false values, numbers (exactly, never rounded), dates, text, `MAYBE`, lists, records and choices, every operator on them, `WHERE` and `LET`, and every rule that is called, in this file or one it imports.
- **Text is compared, not read:** the proof knows whether two texts are the same and which comes first.
  It does not know what a text function gives, such as `STARTSWITH`, `STRINGLENGTH` or `CONCAT`.
- **What no solver can work out** may be anything, as far as the proof knows: what a text function gives, a square root, a logarithm, the clock, `FETCH` and `POST`, an obligation, or an `ASSUME` that is a function.
  An assertion that holds whatever it is, is still proved.
  Otherwise the verdict lists each one with its line.
  Pass the value in as an input of its own, and the assertion can be decided for every value it could have.
- **Lists of any length:** L4 first tries to prove the assertion for every length.
  It holds if it is true for the empty list, and stays true whenever one more item is added.
- **Rules that call themselves, and lists where that does not work,** are followed for 20 steps.
  If the assertion holds that far and more steps are possible, it is proved in part.
  More steps take longer: set them with `--depth` on the command line.
- **Rules that `REFUSE`:** the assertion is proved in part, wherever the rules do answer, with a value at which they refuse.
- **A field that nothing reads** is ignored, whatever its type, and the report names it.
- **A rule with an error** is left out, with everything that uses it, and named. The rest is decided.
  The hover and the Inspector wait until the file has no errors.
- **Not attempted:** the `#ASSERT`s of imported files, and `#ASSERT REFUSED`.
- **Two unknown amounts multiplied together** are hard for any solver, so such an assertion may stay undecided.
- **A counterexample that is no fraction** (for `x TIMES x EQUALS 2`, say) cannot be written in L4, so the assertion is undecided.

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
2. The z3 that comes with `l4`, in the same folder.
3. `z3` on your `PATH`.

If it finds none, it stops and says so (`l4 prove: no SMT solver found: set Z3_EXE or put z3 on PATH`), and exits with status 1: it never reports success without having asked.
A `CVC5_EXE` you set is taken as an instruction too: if it names a file that does not exist, `l4 prove` stops with status 1, even when z3 would have answered everything.
A cvc5 that is there but cannot be run is treated as absent, and the last line of the report says why.

Here is the report for `refund-example.l4` with both assertions above added, each after a blank line:

```
l4 prove  refund-example.l4

  refuted   10:1  #ASSERT `refund for` `the price paid` AT MOST `the price paid`
                  counterexample: `the price paid` = -1
                  the evaluator agrees: the assertion is FALSE there
  proved    12:1  #ASSERT `the price paid` AT LEAST 0 IMPLIES `refund for` `the price paid` AT MOST `the price...

  2 #ASSERTs: 1 proved, 1 refuted
  solver: Z3 version 4.15.4
```

Each `#ASSERT` gets one line, with its line and column and the assertion as you wrote it, and any detail indented below it.
The verdicts are `proved`, `refuted`, `partial` (proved in part), `unknown` (undecided) and `DEFECT` (the prover and the evaluator disagree).
An `#ASSERT` that reads no `ASSUME` is listed with the evaluator's own answer: `holds`, `fails`, `error` or `refused`.
`l4 prove` sends every assertion that reads an `ASSUME` to the solver, even one the evaluator can already answer because its answer does not depend on the `ASSUME`, such as `TRUE OR x EQUALS 1`.
The last lines count the assertions and each verdict, name any field that was ignored, and give the version of each solver that was asked.

### Options

- `--all`: ask about every rule with an input too, with or without an `#ASSERT`. Does it answer for every input? Where does it `REFUSE`? Can a yes-or-no rule be both TRUE and FALSE? This takes longer.
- `--depth N`: how many steps to follow a rule that calls itself, or that walks along a list: from 1 to 1000, 20 if you leave it out.
- `--timeout N`: the seconds each solver, and each run of the evaluator, gets for each assertion: a whole number from 1 to 86400, 10 if you leave it out.
- `--solver z3`, `--solver cvc5`, or both in the order you want: which solvers are asked.
- `--json`: the report as JSON, which also gives the number of sample points at which the evaluator agreed with a proof.
- `--color always|never|auto`: the report's colour.

Without cvc5, an assertion z3 gave no answer to is `unknown`, and a last line of the report says how many were not retried, so you know that installing cvc5 might help.
`l4 prove --help` lists every option.

### Exit status

| status | meaning                                                                                                                                                                                                                                                                |
| ------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0      | nothing was refuted, unknown or in defect: every assertion sent to the solver was proved, and every one the evaluator decided came out TRUE or was a `REFUSE`, the rule's own answer, on which `l4 run` also exits 0                                                   |
| 1      | the file, or a file it imports, has an error (the rest is still reported), an option was wrong, z3 or a solver named with `--solver` could not be found or run, `Z3_EXE` or `CVC5_EXE` names a file that does not exist, or `Z3_MEMORY_MB` is not a whole number of MB |
| 2      | at least one assertion was refuted, or the evaluator itself found one FALSE or saw it raise                                                                                                                                                                            |
| 3      | at least one assertion is unknown or proved in part, and none of the above                                                                                                                                                                                             |
| 4      | a defect (outranks the others)                                                                                                                                                                                                                                         |

So `l4 prove rules.l4 && l4 deploy rules.l4` stops at an assertion that is refuted, unknown, proved only in part or in defect.

### Formulas for the solver

`l4 prove FILE --emit-smt DIR` writes the formula for each assertion to `DIR`, one `.smt2` file each, and stops without running a solver.
Each file is named after the source file and the assertion's line and column (`refund-example-10-1.smt2`), starts with a comment naming the assertion and its position, and is the same text, byte for byte, that `l4 prove` gives each solver when it does run one, so any other solver can be given exactly the same question.
An assertion with [limits](#limits) has two: the question within them (`…-within.smt2`), which is asked first, and the question without.
Attach it when you report a disagreement between the prover and the evaluator.
The name carries only the file's base name, so give each source file its own `DIR`: a second run over another `refund-example.l4` would overwrite the first run's files.
Within one run, two formulas that would land on one name stop the run with an error and write neither.
The files are standard SMT-LIB2, the solvers' common text format; every name from your file is prefixed (`|l4_the price paid|`), so none can collide with a name the solver reserves for itself, such as `pi`.

---

## Next steps

- [Run the checks](running-checks.md): prove, and the other checks, from Legalese AI, the editor or the command line.
- [Test your rules](testing-your-rules.md): `#EVAL`, `#ASSERT` and `#TRACE`, which check a rule at the inputs you give it.
- [ASSUME](../../reference/types/ASSUME.md): facts whose value is supplied from outside.
- [l4 prove](l4-cli/prove.md): the command at a glance, with its options.
