# Proving an assertion: `l4 prove`

A test checks a rule at the inputs someone thought to try.
A proof checks it at every input there is.
`l4 prove` turns some of your `#ASSERT` lines from tests into proofs, and when one is false it hands you an input that shows it.

## Why you would want a proof, not a test

Suppose a rule says a refund is never more than the price paid, and you write that down as an `#ASSERT`.
If the assertion mentions a particular price, `l4 run` checks it at that price, and it tells you nothing about the other prices.
The insurance-payout mistakes that matter are the ones at an input nobody wrote down: a boundary, a zero, a combination of two conditions that each looked harmless.

So you can write the assertion about _any_ price instead, by making the price a section `GIVEN`:

```l4
§ `Refunds`
    GIVEN price IS A NUMBER

GIVEN p IS A NUMBER
GIVETH A NUMBER
`refund for` p MEANS p TIMES 0.9

#ASSERT `refund for` price AT MOST price
```

`l4 run` cannot decide that assertion, because it has no price to compute with: it reports "assertion could not be evaluated".
`l4 prove` can, because it does not compute with one price.
It asks a different kind of program whether _any_ price makes the assertion false.

That program is an **SMT solver** ("satisfiability modulo theories"): given a logical formula over numbers, true-or-false values and records, it either finds values that make the formula true, or establishes that none exist.
`l4 prove` writes down "the assertion is false" as such a formula and hands it to the solver.
If the solver finds no solution, the assertion holds everywhere, and the verdict is `proved`.
If it finds one, that solution is a counterexample, and the verdict is `refuted`.
(The assertion above is refuted, at `price = -1`: a negative price gets a refund larger than itself. Whether that matters is a question about the rule, which is exactly what the counterexample is for.)

`l4 prove` uses [z3](https://github.com/Z3Prover/z3), a free solver from Microsoft Research.
Where z3 gives no answer, it also asks [cvc5](https://cvc5.github.io/), another free solver, if you have it installed.
No solver settles every question, and these two are good at different ones: each settles some that the other runs out of time on.

## Running it

Install z3 (`brew install z3`, `apt install z3`, or a release from the z3 repository), then:

```
l4 prove FILE.l4
```

`l4 prove` looks for the solver in `Z3_EXE` if you set it, and otherwise for `z3` on your `PATH`.
If it finds none, it stops and says so (`l4 prove: no SMT solver found: set Z3_EXE or put z3 on PATH`), and exits 1: it never reports success without having asked.

cvc5 is optional.
To use it, install it from [its releases page](https://github.com/cvc5/cvc5/releases), which publishes ready-built programs for Linux, macOS and Windows, and put it on your `PATH` or set `CVC5_EXE` to it.
Without it, `l4 prove` works as it does with z3 alone; [Two solvers](#two-solvers) says what changes when it is there.
A `CVC5_EXE` you set is taken as an instruction, though: if it names a file that does not exist, `l4 prove` stops and exits 1, as it does for `Z3_EXE`, even when z3 would have answered everything.
A cvc5 that is there but cannot be run is treated as absent, and the last line of the report says why.

This is the report for `assert-raises.l4`, a file in L4's own test corpus whose section takes `x IS A NUMBER` and `b IS A BOOLEAN`:

```
l4 prove: examples/ok/assert-raises.l4
  decided  assert-raises.l4:11:1-34  #ASSERT (1 DIVIDED BY 0) EQUALS 1
      not an obligation: the evaluator reports an error: Division by zero in the operation: DIVIDED BY
  ...
  refuted  assert-raises.l4:15:1-19  #ASSERT x EQUALS 1
      counterexample: x = 0
      the evaluator agrees: the assertion is FALSE there
  ...
  decided  assert-raises.l4:19:1-29  #ASSERT TRUE OR x EQUALS 1
      by evaluation: assertion satisfied
  refuted  assert-raises.l4:25:1-10  #ASSERT b
      counterexample: b = FALSE
      the evaluator agrees: the assertion is FALSE there
  ...
coverage: 9 #ASSERT: 5 decided by evaluation, not re-proved; 4 obligations: 0 proved, 4 refuted, 0 unknown
not attempted: well-definedness obligations that no #ASSERT asks for; #ASSERTs in imported files
solver: Z3 version 4.16.0 - 64 bit
```

## Reading the verdicts

Each `#ASSERT` gets one line.

- **`proved`**: no value of what the assertion reads makes it false, or makes it raise an error. The line also says at how many sample points the ordinary evaluator was asked and agreed (see below).
- **`refuted`**: here are values at which it is false, or at which evaluating it raises an error (a division by zero, say). A point where the assertion _raises_ counts against it: an assertion that crashes for some input does not hold for that input.
- **`unknown`**: no verdict, with the reason. Usually `out of fragment: …`, naming what `l4 prove` cannot reason about (see the limits below); sometimes a timeout, or the solver itself saying it does not know.
- **`decided`**: not sent to the solver at all, but still counted in the exit status: if the evaluator found the assertion FALSE, or it raised, the file fails as a refutation does. Either `l4 run` could already decide it (it reads no section `GIVEN`, or its answer does not depend on one, like `TRUE OR x EQUALS 1`), or evaluating it raised an error for a reason other than a missing input. These are counted, and not proved again.
- **`ENCODING DEFECT`**: `l4 prove`'s own translation of your rules and L4's evaluator disagree, so it will not give a verdict it cannot stand behind.
  The disagreement shows up in a few ways: the evaluator says the assertion holds at a counterexample the solver found; the solver counts the assertion as defined at its counterexample where the evaluator says it raises an error; a proof fails one of the evaluator's spot checks (below); or something is wrong before any solver is asked, such as the text written for the solver declaring a name twice, or a solver answer that cannot be read.
  It is a bug in `l4 prove`, with one exception that is known and not fixed (a record read whole, under Limits), and not a fact about your rules; it exits with status 4 so that nobody reads it as a verdict.
  What to do: do not rely on that assertion's line, either way.
  The line says where the two disagree, and running `l4 run` at those values in a copy of your rule shows which side is right.
  Then report it, with the file, at [smucclaw/l4-ide](https://github.com/smucclaw/l4-ide/issues), unless it is the known case under Limits; `--emit-smt` (below) gives the exact question the solver was asked.
  The other assertions in the file keep the verdicts they were given.

The last lines say what was covered: how many assertions, how many the evaluator decided, and the count of each verdict (an assertion that the evaluator did not decide is called an _obligation_ there, whether or not it could be sent to the solver: one that is out of fragment is counted as an unknown obligation); what was not attempted; and the version of each solver that was asked.

### Every answer is checked twice

`l4 prove` has to translate your rules into the solver's language, and a translation can be wrong.
So it does not take the solver's word for anything:

- A **counterexample** is run back through the ordinary L4 evaluator, the same one `l4 run` uses, with the solver's values filled in. It is reported as `refuted` only if the evaluator agrees the assertion fails there.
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

z3 is asked first, about every assertion sent to a solver.
cvc5 is asked only about an assertion z3 gave no answer to: z3 ran out of time, could not be started, crashed, ran out of memory, or said itself that it does not know.
Where z3 answered, cvc5 is not asked, and the report is what it would have been without cvc5.
A z3 that starts and then prints something `l4 prove` cannot read is not taken to have given no answer: that is an `ENCODING DEFECT`, as it was before there was a second solver, and cvc5 is not asked.
A z3 that crashes, is killed, stops with a status other than 0 and 1, prints nothing, or runs out of memory has given no answer, as one that runs out of time has, whatever it printed first (`sat` and then a crash is not a `sat`): its row says what the exit status was, and cvc5 is asked next.
cvc5's exit statuses have not been measured, so cvc5's output is read whatever its status; it has given no answer when it prints nothing, prints what cannot be read, says unknown, or runs out of memory.
z3 is started with a limit of 2048 MB of memory, and an assertion that needs more is `unknown`, with "the solver ran out of memory" as the reason, and cvc5 is asked next; cvc5's memory is not limited by `l4 prove`, and the question that used up z3's memory is the very one it gets.

cvc5 is given exactly the script z3 was given, and the same time: `--timeout` is the time each solver gets for each assertion, so an assertion neither solver can settle takes up to twice that.
When cvc5 settles one, its line says so, and gives z3's reason.
This is the report for a claim that a grant, rounded to a whole number, never shrinks as the months it is paid for grow: z3 does not settle it in 10 seconds, and cvc5 proves it in a fraction of one.

```
  proved   floor-monotone.l4:16:1-38  #ASSERT `grant is monotone in months`  (the evaluator agreed at 64 sample points)
      proved by cvc5 after z3 gave no answer: timeout after 10s
coverage: 1 #ASSERT: 0 decided by evaluation, not re-proved; 1 obligation: 1 proved, 0 refuted, 0 unknown
not attempted: well-definedness obligations that no #ASSERT asks for; #ASSERTs in imported files
solver: Z3 version 4.16.0 - 64 bit
second solver: cvc5 1.4.2 [git 282d5e0 on branch HEAD], asked where z3 gave no answer: 1 obligation
```

When neither settles an assertion, the verdict is `unknown`, with z3's reason first and then cvc5's.
In outline, for an assertion on line 12 of a file `rules.l4` (the name, the position and the elided assertion are made up; the two reason lines are what `l4 prove` prints):

```
  unknown  rules.l4:12:1-60  #ASSERT …
      timeout after 10s
      cvc5, asked next, gave no answer either: timeout after 10s
```

Without cvc5 installed, an assertion z3 gave no answer to is `unknown` exactly as before, and one line at the end says how many were not retried, so you know that installing cvc5 might help.
If z3 answered everything, that line is not printed.

Output from cvc5 that `l4 prove` cannot read counts as no answer, so a cvc5 that prints something unexpected leaves an `unknown` as it was rather than turning it into a failure.
An answer from cvc5 that the evaluator disagrees with is still an `ENCODING DEFECT`, as one from z3 is.
An answer from cvc5 that cannot be checked leaves the verdict `unknown`: a counterexample with a value that is not a rational number, say (see the limits below).
Its row gives that reason, and then what cvc5 said, as in `cvc5 said sat after z3 gave no answer: timeout after 10s`.

`--solver` chooses the solvers and the order to ask them in:

| you write                   | what is asked                                               |
| --------------------------- | ----------------------------------------------------------- |
| nothing                     | z3, then cvc5 where z3 gave no answer, if cvc5 is installed |
| `--solver z3`               | z3 alone, as before there was a second solver               |
| `--solver cvc5`             | cvc5 alone; z3 need not be installed                        |
| `--solver cvc5 --solver z3` | cvc5 first, then z3 where cvc5 gave no answer               |

A solver you name with `--solver` must be found, or the run stops with exit status 1; only the cvc5 of the first row is optional.
Whichever solver is asked first is held to the strict reading: output from it that `l4 prove` cannot read is an `ENCODING DEFECT`.
Only the solver asked second gets the leniency above, so with `--solver cvc5` alone, cvc5 is read as strictly as z3 is by default.

### Exit status

| status | meaning                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0      | nothing was refuted, unknown or in defect: every assertion sent to the solver was proved, and every one the evaluator decided came out TRUE or was a `REFUSE`, the rule's own answer, on which `l4 run` also exits 0                                                                                                                                                                                                                                                                                                                                                       |
| 1      | the file did not check, an option was wrong, z3 or a solver named with `--solver` could not be found or run, `Z3_EXE` or `CVC5_EXE` names a file that does not exist, or an evaluation went past `--eval-timeout` or `--max-eval-memory-mb` (the run stops there, after printing the report, in which every assertion the solver answered is unknown, those before the stop included, because the evaluator's check of the solver's answer runs after every evaluation; one whose question the solver rejected is still an encoding defect, and the status is 1 even then) |
| 2      | at least one assertion was refuted, or the evaluator itself found one FALSE or saw it raise                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| 3      | at least one assertion is unknown, and none of the above                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| 4      | an encoding defect (outranks 2 and 3, but not 1: a run stopped at an evaluation limit exits 1)                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |

### Seeing what was sent to the solver

`l4 prove FILE --emit-smt DIR` writes the formula for each assertion to `DIR`, one `.smt2` file each, and stops without running a solver.
Each file is named after the source file and the assertion's line and column (`refunds-8-1.smt2`), starts with a comment naming the assertion's position, and is the same text, byte for byte, that `l4 prove` gives each solver when it does run one, so any other solver can be given exactly the same question.
The name carries only the file's base name, so give each source file its own `DIR`: a second run over another `refunds.l4` would overwrite the first run's files.
Within one run, two scripts that would land on one name stop the run with an error and write neither.
The files are standard SMT-LIB2, the solvers' common text format, so any SMT-LIB2 solver can read them; every name from your file is prefixed (`|l4_price|`), so none can collide with a name the solver reserves for itself, such as `pi`.
Choice names are spelled in letters, digits and a few marks only, and so are record type names where they build a record, because cvc5 1.1.2 cannot read a quoted name in the question of which choice a value holds: `` `pale blue` `` appears as `l4C_pale_u20_blue`, with the space as its character code in hexadecimal, and when two types each have a choice called `red`, one of them appears as `l4C_red_2`.

## A worked example: a rebate that pays too much to the poor

New Zealand's rates rebate gives a ratepayer on a low income some of their council rates back.
A 2019 conference deck, "Multilateral Isomorphism in L4", encodes it in L4 and prints the rule in words.
The deck's rendering, with its spacing tidied, is:

> so much of the rates payable for that rating year in respect of the property as represents two-thirds of the amount by which those rates exceed 160.00 reduced by $1 for each $8 by which the ratepayer's income for the preceding tax year exceeded 25180.00, that last-mentioned amount being increased by 500.00 in respect of each person who was a dependant of the ratepayer; or 630.00, whichever amount is smaller

The rule in this example, and every number in it, is the deck's.
The wording above has not been checked against the Act, so no section of the Act is named here.

The deck starts from code that had a bug, which it found by charting the rule's output.
You can see the bug in one clause of that wording: "reduced by $1 for each $8 by which the income _exceeded_ 25180".
A ratepayer with an income of 20000 has not exceeded 25180, so nothing should be taken off.
The buggy code took off a _negative_ amount, which adds to the rebate:

```l4
-- the buggy rule: the income excess is a bare MINUS
`income excess` income dependants MEANS
  FLOOR ((income MINUS `allowable income` dependants) DIVIDED BY 8)
```

At rates of 1000, an income of 20000 and no dependants, the income excess comes out as -648.
Two-thirds of the 840 by which the rates exceed 160 is 560, and taking off -648 makes 1208, which the maximum of 630 then cuts down.
So the buggy rule pays 630, where the right answer is 560.
A test at that one input finds the bug, if you happen to test it; the hard part is knowing which input to try.

Write that wording down as an assertion about _any_ ratepayer, by making the rates, the income and the number of dependants section `GIVEN`s:

```l4
§ `Any ratepayer`
    GIVEN rates      IS A NUMBER
          income     IS A NUMBER
          dependants IS A NUMBER

-- "two-thirds of the amount by which those rates exceed 160, reduced by ..."
-- so the reduction cannot lift the rebate above two-thirds of the rates excess
#ASSERT `rebate` rates income dependants AT MOST (2 TIMES `rates excess` rates) DIVIDED BY 3
```

Then one command, `l4 prove rates-rebate-buggy.l4`, a file in L4's own tests (`jl4/tests-cli/fixtures/prove/`):

```
  refuted  rates-rebate-buggy.l4:76:1-93  #ASSERT (rebate OF rates, income, dependants) AT MOST ((2 TIMES (`rates excess` OF rates)) DIVIDED BY 3)
      counterexample: rates = 160.25, income = 23898, dependants = 0
      the evaluator agrees: the assertion is FALSE there
```

Read the counterexample as a case to try.
The rates are 160.25, which is 25 cents over the 160, so two-thirds of the excess is about 17 cents.
The income of 23898 is below 25180, so the excess is -161 and the rule adds 161 to the 17 cents.
The rule never pays more than the rates themselves, so the rebate is 160.25: the whole of the rates, where the rule's words allow 17 cents.
The line "the evaluator agrees" means the same evaluator that `l4 run` uses was given these three values and also found the assertion false, so the case is a real one for the rule as written, not an artefact of the translation.
The solver chooses the values it reports: another version of z3 may report different ones, and a free choice can be an odd one (a negative number of dependants, say), which is a reason to read a counterexample and not only count it.

The fixed rule clamps the income excess at zero before it divides, so a low income earns no bonus (`max 0 x` is the larger of 0 and x):

```l4
`income excess` income dependants MEANS
  FLOOR ((max 0 (income MINUS `allowable income` dependants)) DIVIDED BY 8)
```

Run `l4 prove` on `rates-rebate-fixed.l4`, which has the same assertion, and the verdict is `proved`: no rates, income or number of dependants makes the rebate exceed its ceiling.
At rates of 1000 and an income of 20000 the fixed rule pays 560, the figure above.

A proof answers the question you asked, and only that.
The assertion most people write first is "the rebate never rises when income rises".
It is true of the buggy rule as well, so it could not have found this bug.
The reason is that income reaches the rebate only through the income excess, and a larger income never makes that excess smaller; the buggy rule's mistake is that the excess can be negative, which makes the rebate too _large_ for a low income, and not that the rebate moves the wrong way.
With the rounding down taken out of the income excess, `l4 prove` proves it of both rules (`rates-rebate-no-floor.l4`); with the rounding down left in, z3 gives no verdict on the buggy rule (see the limits below).
The assertion that found the bug is the one that restates the rule's own words: the property to assert is the sentence of the rule, not an intuition about how the outcome should behave.

## Limits

These are stated here because you would otherwise find them out from a wrong conclusion.

- **What is in range.** True-or-false values, numbers (exactly, as fractions, never rounded), records and choices (`DECLARE … HAS` and `IS ONE OF`), `IF`, `BRANCH`, `CONSIDER`, the arithmetic and comparison operators, `MODULO`, `ROUND`, `FLOOR` and `CEILING` (all exact, with L4's own rounding: `ROUND` rounds a half to the even neighbour), local `WHERE` / `LET` names, and calls to other rules, in this file or one it imports, which are followed all the way down.
- **What is refused,** as `unknown (out of fragment: …)`: text (`STRING`), dates, lists, `MAYBE` and other types that take a parameter, rules that call themselves, functions passed as values, local definitions with parameters, `SQRT`, `LN` and the other functions with irrational results, and obligations, permissions and the rest of the regulative layer.
- **A type that contains itself with no other form** (a record whose only way to be built is from another of itself, even as a field of another type) gives `unknown`, and the solver is not asked: the solver cannot represent such a type, so `l4 prove` does not try.
  L4 can build a value of such a type, lazily, so it is not a type without values, and a choice that has one in an arm is refused as a whole, though its other options could have been proved over.
- **A proof about a recursive type covers its finite values.**
  L4 can also build a value that refers to itself (`DECIDE ring IS Link 1 ring`, for a `Link` that holds the rest of the chain), and a proof does not cover it.
- **A question that is too large** is `unknown`, with "too large to send to a solver" as the reason.
  This is a backstop for a question whose full text would be enormous.
  What reaches it is a `CONSIDER` whose subject is itself a `CONSIDER`, written inline eight deep (six do not): each arm reads its subject again, and a subject written inline is written out each time.
  A chain of `WHERE` or `LET` names, each built from the one before and used more than once, `ROUND`s inside `ROUND`s, calls of a rule inside calls of it, and the comparison with `EQUALS` of two records that nest many levels deep and that rules return, are each written down once or in one step, and do not reach it.
- **A record nested very deep** gives `unknown`.
  If the smallest value of its type has more than half a million parts (two fields at each of twenty levels, say), the evaluator cannot be asked to check a proof over it, so the proof is not given.
- **Only assertions.** It proves what you asserted. It does not, on its own, look for divisions that can divide by zero or `CONSIDER`s that miss a case anywhere else in the file.
- **Only this file's section `GIVEN`s.** An assertion that reads a section `GIVEN` declared in an imported file is `unknown`, because its counterexample could not be checked against the evaluator.
- **Only this file's assertions.** The `#ASSERT`s of imported files are not attempted, and neither are `#ASSERT REFUSED` lines.
- **Rules from other files are followed but not pre-checked.** A safety check that runs before the solver (for side effects, refusals and the like) sees only the file you named; when a proof relies on rules from an imported file, the report names them.
- **A counterexample that needs an irrational number** (for `x TIMES x EQUALS 2`, say) cannot be given as an L4 value, so the verdict is `unknown (model value not a rational: …)`, even though the assertion is refutable.
- **Arithmetic that multiplies two unknowns together** is harder for any solver; z3 often still decides it, cvc5 sometimes decides what z3 cannot, and when neither does the verdict is `unknown` with that reason.
- **Rounding down (`FLOOR`) across two unknown inputs can defeat z3, even for a true statement.**
  In the worked example above, "the buggy rebate never rises when income rises" is true.
  With z3 4.16.0 and no cvc5 installed, `l4 prove` reports it `unknown`, with the reason `timeout after 10s` at the default timeout and `timeout after 120s` with `--timeout 120`.
  It has not been tried with cvc5, which `l4 prove` asks next where it is installed; [Two solvers](#two-solvers) above shows cvc5 proving a claim that z3 did not settle in 10 seconds, about a grant rounded to a whole number with `FLOOR`.
  The same question is proved of the fixed rule, and of both rules once the `FLOOR` is taken out, each in a run of about a second or less.
  `unknown` is the honest answer, and it is not a counterexample.
  Treat it as "not decided": say so, run it again with cvc5 installed, or restate the question without the rounding.
- **cvc5 is a second chance, not a second opinion.**
  It is not asked to confirm what z3 proved or refuted; the evaluator's checks above are what stand behind every answer.
  And when z3 finds a counterexample that cannot be written as an L4 number (above), cvc5 is not asked for another.
- **Only `l4 prove` asks cvc5.**
  [`l4 coverage`](coverage.md) and `l4 export catala` use z3 alone.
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
