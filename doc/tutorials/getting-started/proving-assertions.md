# Prove an assertion for every input

Check that a rule holds for every input there is, not only the ones you thought to try, with `l4 prove`.

**Before you start:** [Test your rules](testing-your-rules.md), which introduces `#ASSERT`, and [ASSUME](../../reference/types/ASSUME.md).

A test checks a rule at the inputs someone thought to try.
A proof checks it at every input there is.
`l4 prove` turns some of your `#ASSERT` lines from tests into proofs, and when one is false it hands you an input that shows it.

**Complete example:** [refund-example.l4](refund-example.l4)

---

## Why you would want a proof, not a test

Suppose a rule says a refund is never more than the price paid, and you write that down as an `#ASSERT`.
If the assertion names a particular price, `l4 run` checks it at that price, and tells you nothing about the other prices.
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

`l4 run` cannot decide that assertion, because it has no price to compute with: it reports "assertion could not be evaluated", and exits with a failure.
`l4 prove` can decide it, because it does not compute with one price.
It asks a different kind of program whether _any_ price makes the assertion false.

That program is an **SMT solver** ("satisfiability modulo theories"): given a logical formula over numbers, true-or-false values and records, it either finds values that make the formula true, or establishes that none exist.
`l4 prove` writes down "the assertion is false" as such a formula and hands it to the solver.
If the solver finds no solution, the assertion holds everywhere, and the verdict is `proved`.
If it finds one, that solution is a **counterexample**, and the verdict is `refuted`.

`l4 prove` uses [z3](https://github.com/Z3Prover/z3), a free solver from Microsoft Research.
Where z3 gives no answer, it also asks [cvc5](https://cvc5.github.io/), another free solver, if you have it installed.
No solver settles every question, and these two are good at different ones: each settles some that the other runs out of time on.

---

## Running it

Install z3 (`brew install z3`, `apt install z3`, or a release from the z3 repository), then:

```bash
l4 prove refund-example.l4
```

`l4 prove` looks for the solver in `Z3_EXE` if you set that variable, and otherwise for `z3` on your `PATH` only, never in the current folder.
If it finds none, it stops and says so (`l4 prove: no SMT solver found: set Z3_EXE or put z3 on PATH`), and exits with status 1: it never reports success without having asked.

cvc5 is optional.
To use it, install it from [its releases page](https://github.com/cvc5/cvc5/releases), which publishes ready-built programs for Linux, macOS and Windows, and put it on your `PATH` or set `CVC5_EXE` to it.
Without it, `l4 prove` works as it does with z3 alone; [Two solvers](#two-solvers) says what changes when it is there.
A `CVC5_EXE` you set is taken as an instruction, though: if it names a file that does not exist, `l4 prove` stops with status 1, as it does for `Z3_EXE`, even when z3 would have answered everything.
A cvc5 that is there but cannot be run is treated as absent, and the last line of the report says why.

Here is the report for `refund-example.l4` with the assertion above added and then a second one, each after a blank line, that says the same thing for a price that is not negative:

```l4
#ASSERT `the price paid` AT LEAST 0 IMPLIES `refund for` `the price paid` AT MOST `the price paid`
```

```
l4 prove  refund-example.l4

  refuted   10:1  #ASSERT `refund for` `the price paid` AT MOST `the price paid`
                  counterexample: `the price paid` = -1
                  the evaluator agrees: the assertion is FALSE there
  proved    12:1  #ASSERT `the price paid` AT LEAST 0 IMPLIES `refund for` `the price paid` AT MOST `the price...

  2 #ASSERTs: 1 proved, 1 refuted
  solver: Z3 version 4.16.0
```

The first assertion is refuted, at `` `the price paid` = -1 ``: a negative price gets a refund larger than itself.
Whether that matters is a question about the rule, and that is what the counterexample is for.
The second assertion, which rules out negative prices, is proved.

### In the editor

In VS Code, hover an `#ASSERT` that reads an ASSUME to see its verdict.
The hover runs the same check on that one assertion, giving each solver two seconds, and runs nothing until you hover.

Click **Track result** above the `#ASSERT` to keep its verdict in the Inspector.
After an edit, the Inspector checks it again once you stop typing, while the Inspector is open.
It runs a solver only if the edit changed the assertion or what it reads.

---

## Reading the verdicts

Each `#ASSERT` gets one line, with its line and column and the assertion as you wrote it, and any detail indented below it.

- **`proved`**: no value of what the assertion reads makes it false, or makes it raise an error.
  `--json` also gives the number of sample points at which the ordinary evaluator was asked and agreed (see below).
- **`refuted`**: here are values at which it is false, or at which evaluating it raises an error (a division by zero, say).
  A point where the assertion _raises_ counts against it: an assertion that crashes for some input does not hold for that input.
- **`unknown`**: no verdict, with the reason.
  Usually `out of fragment: …`, which means the assertion uses something `l4 prove` cannot reason about (see the limits below); sometimes a timeout, or the solver itself saying it does not know.
- **`holds`**, **`fails`**, **`error`** or **`refused`**: not sent to the solver at all, because the assertion reads no `ASSUME`, so `l4 run` already decides it, and this is its answer.
  It is still counted in the exit status: if the evaluator found the assertion FALSE, or it raised an error, the file fails as a refutation does.
- **`DEFECT`**: `l4 prove`'s own translation of your rules and L4's evaluator disagree, so it will not give a verdict it cannot stand behind.
  The disagreement shows up in a few ways: the evaluator says the assertion holds at a counterexample the solver found; the solver counts the assertion as defined at its counterexample where the evaluator says it raises an error; a proof fails one of the evaluator's spot checks (below); or something is wrong before any solver is asked, such as the text written for the solver declaring a name twice, or a solver answer that cannot be read.
  It means a fault in `l4 prove`, not in your rules, except in the one case under Limits where the solver reads a record whole; it exits with status 4 so that nobody reads it as a verdict.
  What to do: do not rely on that assertion's line, either way.
  The line says where the two disagree, and running `l4 run` at those values in a copy of your rule shows which side is right.
  Then report it, with the file, at [legalese/l4-ide](https://github.com/legalese/l4-ide/issues), unless it is that case under Limits; `--emit-smt` (below) gives the exact question the solver was asked.
  The other assertions in the file keep the verdicts they were given.

The last lines count the assertions and each verdict, name any rules from imported files that a proof relied on, and give the version of each solver that was asked.
`--json` gives the same report as JSON, and `--color always|never|auto` sets its colour.

### Every assertion that reads an ASSUME is sent to the solver

An `#ASSERT` that reads an `ASSUME` says something about every value the `ASSUME` could take.
`l4 prove` sends every such assertion to the solver, and checks what the solver says against the evaluator at real values (below).
That includes one that `l4 run` can already answer because its answer does not depend on the `ASSUME`, such as `TRUE OR x EQUALS 1`: `l4 prove` proves it.

### Every answer is checked twice

`l4 prove` has to translate your rules into the solver's language, and a translation can be wrong.
So it does not take the solver's word for anything:

- A **counterexample** is run back through the ordinary L4 evaluator, the same one `l4 run` uses, with the solver's values filled in.
  It is reported as `refuted` only if the evaluator agrees the assertion fails there.
- A **proof** is spot-checked: the evaluator is run at up to 64 sample points, and must say TRUE at each.
  This catches a translation that proves too much.

### What the spot check tries

The sample points are chosen where mistakes are most likely:

- **Numbers:** zero, a half, and the numbers your rule writes, with the whole numbers and halves either side of each and the points between them.
- **True-or-false values:** both.
- **Choices:** every option, as far as the points allow.
- **Two inputs of the same type:** equal at some point and different at another.
- **Records:** combinations of their fields' values, chosen the same way.

The points are the same on every run.

64 points cannot try everything.
With many inputs, a choice of many options, or records nested deep, some values and combinations are not tried, and a very large record is checked at fewer points; the report says when the check stopped early, and names any option that no point used.
A rule that is wrong only at a value the check did not try can still pass it: the spot check catches a wrong translation, and it is the solver's answer that proves.

Both checks apply to every answer, whichever solver gave it.

### Two solvers

z3 is asked about every assertion that goes to a solver.
cvc5, if you have it, is asked only about an assertion z3 gave no answer to: z3 ran out of time, crashed, ran out of memory, or said itself that it does not know.
When cvc5 settles one, its line says so and gives z3's reason; when neither does, the verdict is `unknown`, with both reasons.
A z3 that crashes, is killed, stops with a status other than 0 and 1, prints nothing, or runs out of memory has given no answer either, whatever it printed first: `sat` and then a crash is not a `sat`, and its row says what the exit status was.
cvc5's answer is read whatever its exit status: it has given no answer when it prints nothing, prints what cannot be read, says unknown, or runs out of memory.
z3 is started with a limit of 2048 MB of memory (set `Z3_MEMORY_MB` to another number of MB to change it), and an assertion that needs more is `unknown`, with "the solver ran out of memory" as the reason, unless cvc5 is installed and answers it.
cvc5 is given the same script, and cvc5's memory is not limited by `l4 prove`: the question that used up z3's memory is the very one it gets.
The two checks above apply to every answer, whichever solver gave it.
`--timeout` is the time each solver gets for each assertion, in whole seconds from 1 to 86400 (10 if you leave it out), and `--solver z3`, `--solver cvc5`, or both in the order you want, choose which are asked (`l4 prove --help` lists the options).
Without cvc5, an assertion z3 gave no answer to is `unknown`, and a last line of the report says how many were not retried, so you know that installing cvc5 might help.

### Exit status

| status | meaning                                                                                                                                                                                                                                    |
| ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 0      | nothing was refuted, unknown or in defect: every assertion sent to the solver was proved, and every one the evaluator decided came out TRUE or was a `REFUSE`, the rule's own answer, on which `l4 run` also exits 0                       |
| 1      | the file, or a file it imports, did not check, an option was wrong, z3 or a solver named with `--solver` could not be found or run, `Z3_EXE` or `CVC5_EXE` names a file that does not exist, or `Z3_MEMORY_MB` is not a whole number of MB |
| 2      | at least one assertion was refuted, or the evaluator itself found one FALSE or saw it raise                                                                                                                                                |
| 3      | at least one assertion is unknown, and none of the above                                                                                                                                                                                   |
| 4      | a defect (outranks the others)                                                                                                                                                                                                             |

So `l4 prove rules.l4 && l4 deploy rules.l4` stops at an assertion that is refuted, unknown or in defect.

### Seeing what was sent to the solver

`l4 prove FILE --emit-smt DIR` writes the formula for each assertion to `DIR`, one `.smt2` file each, and stops without running a solver.
Each file is named after the source file and the assertion's line and column (`refund-example-10-1.smt2`), starts with a comment naming the assertion's position, and is the same text, byte for byte, that `l4 prove` gives each solver when it does run one, so any other solver can be given exactly the same question.
The name carries only the file's base name, so give each source file its own `DIR`: a second run over another `refund-example.l4` would overwrite the first run's files.
Within one run, two formulas that would land on one name stop the run with an error and write neither.
The files are standard SMT-LIB2, the solvers' common text format; every name from your file is prefixed (`|l4_the price paid|`), so none can collide with a name the solver reserves for itself, such as `pi`.

---

## Limits

These are stated here because you would otherwise find them out from a wrong conclusion.

- **What is in range.** True-or-false values, numbers (exactly, as fractions, never rounded), records and choices (`DECLARE … HAS` and `IS ONE OF`), `IF`, `BRANCH`, `CONSIDER`, the arithmetic and comparison operators, `MODULO`, `ROUND`, `FLOOR` and `CEILING` (all exact, with L4's own rounding: `ROUND` rounds a half to the even neighbour), local `WHERE` / `LET` names, and calls to other rules, in this file or one it imports, which are followed all the way down.
- **What is refused,** as `unknown (out of fragment: …)`: text (`STRING`), dates, lists, `MAYBE` and other types that take a parameter, rules that call themselves, functions passed as values, local definitions with parameters, `SQRT`, `LN` and the other functions with irrational results, and obligations, permissions and the rest of the regulative layer.
- **Only assertions.** It proves what you asserted.
  It does not, on its own, look for divisions that can divide by zero or `CONSIDER`s that miss a case anywhere else in the file.
- **Only this file's `ASSUME`s.** An assertion that reads an `ASSUME` declared in an imported file is `unknown`, because its counterexample could not be checked against the evaluator.
- **Only this file's assertions.** The `#ASSERT`s of imported files are not attempted, and neither are `#ASSERT REFUSED` lines.
- **Rules from other files are followed but not pre-checked.** A safety check that runs before the solver (for side effects, refusals, recursion and the like) sees only the file you named; when a proof relies on rules from an imported file, the report names them.
- **A time limit on the evaluator too.** `--timeout` limits each solver, and also each run of the evaluator, which is run at up to 64 values to check a proof and once at each counterexample.
  A rule that does not finish at one of those values in that time leaves its assertion `unknown`, with the value it did not finish at.
- **A counterexample that needs an irrational number** (for `x TIMES x EQUALS 2`, say) cannot be given as an L4 value, so the verdict is `unknown (model value not a rational: …)`, even though the assertion is refutable.
- **Arithmetic that multiplies two unknowns together** is harder for any solver; z3 often still decides it, cvc5 sometimes decides what z3 cannot, and when neither does the verdict is `unknown` with that reason.
- **cvc5 is a second chance, not a second opinion.** It is not asked to confirm what z3 proved or refuted; the evaluator's checks above are what stand behind every answer.
  And when z3 finds a counterexample that cannot be written as an L4 number (above), cvc5 is not asked for another.
- **The solver takes a record's definedness as a whole, where L4 reads only the fields it needs.**
  L4 looks only at the parts of a record that an assertion uses.
  Where a record is built by one constructor right where a field is read, compared with `EQUALS` or matched by a `CONSIDER`, `l4 prove` does the same.
  Where it is not, the record is treated as raising if any part of it would, even where L4 would never look at that part.
  That is so for a record passed to another rule, returned by one, or held in a field of another record, and also for a record built inside the assertion by an `IF`, `BRANCH` or `CONSIDER` and read only in part.
  Every counterexample is run through the evaluator, and the difference shows there.
  If the evaluator still says the assertion fails, the line is `refuted`, with a note that the solver counted it as raising an error.
  If the evaluator says the assertion holds, the line is a `DEFECT`.
  Where the solver counted the assertion as undefined, the line says so; if a record is read whole there, this is the case the `DEFECT` entry above means.
  Either way it can cost you a verdict but cannot give you a wrong one.
- **A type that contains itself with no other form** (a record whose only way to be built is from another of itself, even as a field of another type) gives `unknown`, and the solver is not asked: the solver cannot represent such a type, so `l4 prove` does not try.
  L4 can build a value of such a type, lazily, so it is not a type without values, and a choice that has one in an arm is refused as a whole, though its other options could have been proved over.
- **A proof about a recursive type covers its finite values.**
  L4 can also build a value that refers to itself (`DECIDE ring IS Link 1 ring`, for a `Link` that holds the rest of the chain), and a proof does not cover it.
- **A question that is too large** is `unknown`, with "too large to send to a solver" as the reason.
  This is a backstop for a question whose full text would be enormous.
  What reaches it is a `CONSIDER` whose subject is itself a `CONSIDER`, written inline eight deep (six do not): each arm reads its subject again, and a subject written inline is written out each time.
  A chain of `WHERE` or `LET` names, each built from the one before and used more than once, `ROUND`s inside `ROUND`s, calls of a rule inside calls of it, and the comparison with `EQUALS` of two records that nest many levels deep and that rules return, are each written down once or in one step, and do not reach it.
- **A record nested very deep** gives `unknown`: if the smallest value of its type has more than half a million parts (two fields at each of twenty levels, say), the evaluator cannot be asked to check a proof over it, so the proof is not given.
- **What the evaluator says at a counterexample is shown as it is.** Where it raises, the line carries its message, which can name things you did not write: a field read on the wrong kind of a choice is reported as a `CONSIDER` with no branch for a value written as an internal reference (`square OF &119@rules.l4`), and the advice to add a `WHEN` branch is about a `CONSIDER` your rule does not contain.

---

## Next steps

- [Test your rules](testing-your-rules.md): `#EVAL`, `#ASSERT` and `#TRACE`, which check a rule at the inputs you give it.
- [ASSUME](../../reference/types/ASSUME.md): facts whose value is supplied from outside.
- [Using the l4 CLI](l4-cli.md): the other subcommands.
