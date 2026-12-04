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
`ASSUME` is how L4 writes an input that a file leaves open today, and it is being replaced, so the way you write that input will change.
`l4 prove` works with what exists now, and the examples on this page will change with it.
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

`l4 prove` looks for the solver in `Z3_EXE` if you set that variable, and otherwise for `z3` on your `PATH`.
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
l4 prove: refund-example.l4
  refuted  refund-example.l4:10:1-63  #ASSERT (`refund for` OF `the price paid`) AT MOST `the price paid`
      counterexample: the price paid = -1
      the evaluator agrees: the assertion is FALSE there
  proved   refund-example.l4:12:1-99  #ASSERT (`the price paid` AT LEAST 0) IMPLIES ((`refund for` OF `the price paid`) AT MOST `the price paid`)  (the evaluator agreed at 15 sample points)
coverage: 2 #ASSERT: 0 decided by evaluation, not re-proved; 2 obligations: 1 proved, 1 refuted, 0 unknown
not attempted: well-definedness obligations that no #ASSERT asks for; #ASSERTs in imported files
solver: Z3 version 4.16.0 - 64 bit
```

The first assertion is refuted, at `the price paid = -1`: a negative price gets a refund larger than itself.
Whether that matters is a question about the rule, and that is what the counterexample is for.
The second assertion, which rules out negative prices, is proved.

---

## Reading the verdicts

Each `#ASSERT` gets one line.

- **`proved`**: no value of what the assertion reads makes it false, or makes it raise an error.
  The line also says at how many sample points the ordinary evaluator was asked and agreed (see below).
- **`refuted`**: here are values at which it is false, or at which evaluating it raises an error (a division by zero, say).
  A point where the assertion _raises_ counts against it: an assertion that crashes for some input does not hold for that input.
- **`unknown`**: no verdict, with the reason.
  Usually `out of fragment: …`, which means the assertion uses something `l4 prove` cannot reason about (see the limits below); sometimes a timeout, or the solver itself saying it does not know.
- **`decided`**: not sent to the solver at all, because the assertion reads no `ASSUME`, so `l4 run` already decides it.
  It is still counted in the exit status: if the evaluator found the assertion FALSE, or it raised an error, the file fails as a refutation does.
- **`ENCODING DEFECT`**: `l4 prove`'s own translation of your rules and L4's evaluator disagree, so it will not give a verdict it cannot stand behind.
  The disagreement shows up in a few ways: the evaluator says the assertion holds at a counterexample the solver found; the solver counts the assertion as defined at its counterexample where the evaluator says it raises an error; a proof fails one of the evaluator's spot checks (below); or something is wrong before any solver is asked, such as the text written for the solver declaring a name twice, or a solver answer that cannot be read.
  It is a bug in `l4 prove`, with one exception that is known and not fixed (a record read whole, under Limits), and not a fact about your rules; it exits with status 4 so that nobody reads it as a verdict.
  What to do: do not rely on that assertion's line, either way.
  The line says where the two disagree, and running `l4 run` at those values in a copy of your rule shows which side is right.
  Then report it, with the file, at [smucclaw/l4-ide](https://github.com/smucclaw/l4-ide/issues), unless it is the known case under Limits; `--emit-smt` (below) gives the exact question the solver was asked.
  The other assertions in the file keep the verdicts they were given.

The last lines say what was covered: how many assertions, how many the evaluator decided, and the count of each verdict (an assertion that reads an `ASSUME` and so is not decided by the evaluator is called an _obligation_ there, whether or not it could be sent to the solver: one that is out of fragment is counted as an unknown obligation); what was not attempted; and the version of each solver that was asked.

### Every assertion that reads an ASSUME is sent to the solver

An `#ASSERT` that reads an `ASSUME` says something about every value the `ASSUME` could take.
`l4 run`, with no value to go on, usually stops with "assertion could not be evaluated".
It does not always stop, though.
A `CONSIDER` that has an `OTHERWISE` arm takes that arm when the thing it looks at is an `ASSUME`, as if the value were a choice that none of the `WHEN` arms names, and the assertion comes out `TRUE` or `FALSE` from a value nobody gave.
`ROUND` of an `ASSUME` stops with an internal error instead.
Both are described in [smucclaw/l4-ide#1135](https://github.com/smucclaw/l4-ide/issues/1135), a fault in L4's evaluator.
(A third case, not in that issue: an equality with the `ASSUME` on its right, as in `5 EQUALS x`, is reported by `l4 run` as an equality on types that do not support it.)
The editor shows the same evaluator answers as `l4 run`, so the answer it shows beside such an `#ASSERT` is no better than `l4 run`'s here.
So `l4 prove` does not take `l4 run`'s word for any assertion that reads an `ASSUME`, even when it has an answer: it sends it to the solver, and checks what the solver says against the evaluator at real values.
It also sends an assertion such as `TRUE OR x EQUALS 1`, whose answer does not depend on `x`, and proves it.

### Every answer is checked twice

`l4 prove` has to translate your rules into the solver's language, and a translation can be wrong.
So it does not take the solver's word for anything:

- A **counterexample** is run back through the ordinary L4 evaluator, the same one `l4 run` uses, with the solver's values filled in.
  It is reported as `refuted` only if the evaluator agrees the assertion fails there.
- A **proof** is spot-checked: the evaluator is run at up to 64 sample points, and must say TRUE at each.
  This catches a translation that proves too much.
  What the points hold is under "What the spot check tries" below.
  It is a spot check: a rule that is wrong only at a value that is none of those can pass it, and the solver's answer is what proves.

### What the spot check tries

Each input, and each field of a record, has a list of the values it can take, and the sample points are made from those lists.
For a number the list is, in this order:

1. zero and a half;
2. the smallest and the largest number your rule writes, then the rest of the numbers written, in an order that spreads across their whole range, so that however few are tried, the ones tried are spread over it;
3. a third and a seventh either side of zero, and the other half;
4. the whole number either side of each number written, and a half either side of each;
5. the midpoint between each two neighbouring numbers written.

A number is tried as it is written: `5%` is tried at 5, and `0 MINUS 5` at 0 and 5, not at -5.
For a true-or-false value the list is both values.
For a choice, its options take turns, so every option has had a value before any has a second.
A record's fields are combined into the record's own values the way inputs are combined into points, with up to 256 combinations of fields.
A number held in a record that is itself three or more records down is tried at three values.
A constructor whose every value is too large for the evaluator to check against (more than half a million parts) is left out, and the line says which.

The points are made from the lists by one rule, whether they combine inputs or fields.
When the lists give at most 64 combinations, every combination is a point.
Otherwise there are 64 points, and these are promised, for up to seven inputs unless it says otherwise:

- **Each input's first values.**
  Every input takes each of its first values: the first 64 for one input, the first 58 for two or three, the first 44 for four or five, the first 22 for six or seven, and the first 64 for eight or more.
- **Equal and different.**
  Any two inputs with the same list (two numbers, two choices) take the same value at some point and different values at another.
- **Pairs of first values.**
  Any two inputs meet every pair of their first values, the first three for two or three inputs, the first five for four or five, the first seven for six or seven.
- **Choices.**
  Every option of a choice has a value among the first values of its list.
  Two choices take the same option at some point and different options at another.
  A choice beside a number meets each of its options, when it has no more than the three, five or seven that go with the pairs above, with each of the first three, five or seven numbers.
- **Numbers.**
  Zero, a half, and the smallest and the largest number written are always among the first four values of a number.
  The numbers written are taken in spread order: of N numbers written, the first p taken have no gap of more than 2(N-1)/(p-1), rounded up, places between neighbours in the sorted list.
- **The same every time.**
  The points are the same on every run.

It also stops adding points once the values it has handed to the evaluator add up to a million parts, so two very large records are checked at a few points.
The line says so, and names any constructor that no point used.
A point past that limit is kept only if it is the first to use a constructor and is small (the parts of all such points together stay under 100,000), so that a huge option of a choice does not cost the choice a cheap one.

What is not promised, because 64 points cannot:

- a number past an input's first values, so a rule that writes more numbers than that is checked at those spread over their range;
- an option of a choice past an input's first values, so a choice of more options than that (58 for two or three inputs, 44 for four or five, 22 for six or seven, 64 for one input or for eight or more) is never tried at the later ones;
- a choice held in a record can miss an option even when it has fewer options than that, whether or not other inputs are beside it, because the record's own values put other rows among those of the choice, so its options spread over about twice as many places: a record of a choice of up to 128 options and one true-or-false value, as the only input, is tried at only the choice's first 32;
- two choices held in one record can miss a pair of their options;
- a pair of values past the first three, five or seven, and a combination of three inputs;
- any pair of different values when there are eight or more inputs, or eight or more fields of one record, which may be equal at every point;
- inside a choice, each option has a share of the first values, so a choice of many options holds fewer of each option's numbers, and a choice or a record held by an option holds fewer still: a choice held by an option can be tried at only its first few options.

(These limits of the design are decided by Claude 2026-12-04, pending Meng's review.)

Both checks apply to every answer, whichever solver gave it.

### Two solvers

z3 is asked about every assertion that goes to a solver.
cvc5, if you have it, is asked only about an assertion z3 gave no answer to: z3 ran out of time, crashed, ran out of memory, or said itself that it does not know.
When cvc5 settles one, its line says so and gives z3's reason; when neither does, the verdict is `unknown`, with both reasons.
A z3 that crashes, is killed, stops with a status other than 0 and 1, prints nothing, or runs out of memory has given no answer either, whatever it printed first: `sat` and then a crash is not a `sat`, and its row says what the exit status was.
cvc5's exit statuses have not been measured, so cvc5's output is read whatever its status; it has given no answer when it prints nothing, prints what cannot be read, says unknown, or runs out of memory.
z3 is started with a limit of 2048 MB of memory, and an assertion that needs more is `unknown`, with "the solver ran out of memory" as the reason, unless cvc5 is installed and answers it.
cvc5 is given the same script, and cvc5's memory is not limited by `l4 prove`: the question that used up z3's memory is the very one it gets.
The two checks above apply to every answer, whichever solver gave it.
`--timeout` is the time each solver gets for each assertion, and `--solver z3`, `--solver cvc5`, or both in the order you want, choose which are asked (`l4 prove --help` lists the options).
Without cvc5, an assertion z3 gave no answer to is `unknown`, and a last line of the report says how many were not retried, so you know that installing cvc5 might help.

### Exit status

| status | meaning                                                                                                                                                                                                              |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0      | nothing was refuted, unknown or in defect: every assertion sent to the solver was proved, and every one the evaluator decided came out TRUE or was a `REFUSE`, the rule's own answer, on which `l4 run` also exits 0 |
| 1      | the file did not check, an option was wrong, z3 or a solver named with `--solver` could not be found or run, or `Z3_EXE` or `CVC5_EXE` names a file that does not exist                                              |
| 2      | at least one assertion was refuted, or the evaluator itself found one FALSE or saw it raise                                                                                                                          |
| 3      | at least one assertion is unknown, and none of the above                                                                                                                                                             |
| 4      | an encoding defect (outranks the others)                                                                                                                                                                             |

So `l4 prove rules.l4 && l4 deploy rules.l4` stops at an assertion that is refuted, unknown or in defect, which `l4 run` does not do for a failed assertion.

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
- **No time limit on the evaluator.** `--timeout` limits the solvers, not the evaluator, which is run at up to 64 values to check a proof and once at each counterexample.
  A rule that never finishes at one of those values, a rule that loops, makes `l4 prove` not finish either, and the report, which is printed once every assertion has been checked, is then not printed at all: there is no row for any assertion in that file.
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
  If the evaluator says the assertion holds, the line is an `ENCODING DEFECT`.
  Where the solver counted the assertion as undefined, the line says so, and this is the known case that the `ENCODING DEFECT` entry above means, if a record is read whole there.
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
