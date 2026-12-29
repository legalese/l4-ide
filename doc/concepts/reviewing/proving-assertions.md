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

`l4 prove` looks for the solver in `Z3_EXE` if you set it, then for a `z3` in the folder that holds `l4` (following a link to `l4`, so the z3 the VS Code extension ships beside its `l4` is found), and otherwise for `z3` on your `PATH`; never in the current folder.
If it finds none, it stops and says so (`l4 prove: no SMT solver found: set Z3_EXE or put z3 on PATH`), and exits 1: it never reports success without having asked.

Use z3 4.15.4 or newer: that is the version CI runs `l4`'s tests against and the VS Code extension ships (`etc/z3.pin`), and 4.16.0 works too.
An older z3 can run out of time on claims a current one settles at once, and `l4 prove` can then report them `unknown (timeout after 10s)`.
Ubuntu 24.04's `apt install z3` gives z3 4.8.12: on one claim in `l4`'s own tests ([rounding.l4](../../../jl4/tests-cli/fixtures/prove/rounding.l4), line 40), it gave no answer in 120 seconds, where z3 4.16.0 proved it in a tenth of a second.
A line near the end of `l4 prove`'s output names the z3 it used (`solver: Z3 version …`); [Dates](#dates) has more measurements of the two versions.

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
  For an assertion that is an implication, it says how many of those points met the premises, and a proof whose premises no input can meet is marked `vacuous` (see [When the assertion has premises](#when-the-assertion-has-premises)).
- **`refuted`**: here are values at which it is false, or at which evaluating it raises an error (a division by zero, say). A point where the assertion _raises_ counts against it: an assertion that crashes for some input does not hold for that input.
- **`unknown`**: no verdict, with the reason. Usually `out of fragment: …`, naming what `l4 prove` cannot reason about (see the limits below); sometimes a timeout, or the solver itself saying it does not know.
- **`decided`**: not sent to the solver at all, but still counted in the exit status: if the evaluator found the assertion FALSE, or it raised, the file fails as a refutation does. Either `l4 run` could already decide it (it reads no section `GIVEN`, or its answer does not depend on one, like `TRUE OR x EQUALS 1`), or evaluating it raised an error for a reason other than a missing input. These are counted, and not proved again.
- **`ENCODING DEFECT`**: `l4 prove`'s own translation of your rules and L4's evaluator disagree, so it will not give a verdict it cannot stand behind.
  The disagreement shows up in a few ways: the evaluator says the assertion holds at a counterexample the solver found; the solver counts the assertion as defined at its counterexample where the evaluator says it raises an error; a proof fails one of the evaluator's spot checks (below); or something is wrong before any solver is asked, such as the text written for the solver declaring a name twice, or a solver answer that cannot be read.
  It is a bug in `l4 prove`, with one exception that is known and not fixed (a record read whole, under Limits), and not a fact about your rules; it exits with status 4 so that nobody reads it as a verdict.
  What to do: do not rely on that assertion's line, either way.
  The line says where the two disagree, and running `l4 run` at those values in a copy of your rule shows which side is right.
  Then report it, with the file, at [legalese/l4-ide](https://github.com/legalese/l4-ide/issues), unless it is the known case under Limits; `--emit-smt` (below) gives the exact question the solver was asked.
  The other assertions in the file keep the verdicts they were given.

The last lines say what was covered: how many assertions, how many the evaluator decided, and the count of each verdict (with how many of the proofs were vacuous, when any were) (an assertion that the evaluator did not decide is called an _obligation_ there, whether or not it could be sent to the solver: one that is out of fragment is counted as an unknown obligation); what was not attempted; and the version of each solver that was asked.
Where a claim stayed `unknown` because z3 ran out of time on it, and that z3 is older than the version `l4` is tested with, one more line under these, once in the report, names both versions; `--json` output has no such line.

### Every answer is checked twice

`l4 prove` has to translate your rules into the solver's language, and a translation can be wrong.
So it does not take the solver's word for anything:

- A **counterexample** is run back through the ordinary L4 evaluator, the same one `l4 run` uses, with the solver's values filled in. It is reported as `refuted` only if the evaluator agrees the assertion fails there.
- Where **no solver settles it**, because each ran out of time or said unknown, or because one gave a counterexample that cannot be used, `l4 prove` tries values of its own: the sample points at which it would have checked a proof.
  If the evaluator says the assertion fails at one of them, the verdict is `refuted`, and the line says that the counterexample was found by trying values and not by a solver.
  If it fails at none, the verdict stays `unknown`: trying values can refute an assertion and never prove one.
  The trial ends at the first value at which the evaluator stops at a limit, and after about `--timeout` seconds in all.
- A **proof** is spot-checked: the evaluator is run at up to 64 sample points, and must say TRUE at each.
  This catches a translation that proves too much.
  What the points hold is under "What the spot check tries" below.
  It is a spot check: a rule that is wrong only at a value that is none of those can pass it, and the solver's answer is what proves.

### When it is asked in parts

An assertion about a date that a rule works out says two things: what it says of the date, and that there is one.
`(`add months` d 6) GREATER THAN d` would be `refuted` if there were a day whose date six months on does not exist.
A solver may be able to settle each of the two and not both at once.

So where no solver settles an assertion as a whole, and a trial of values does not refute it, `l4 prove` asks again in parts:

1. the claim, read as if every value in it existed;
2. for each rule that it reads and that could fail, whether that rule gives a value **for every input of its types**;
3. whether anything else in the assertion can fail.

Only where all of it is proved is the assertion `proved`, and the evaluator spot-checks that proof as it does any other.
The line then says that it was asked in parts, and of how many questions.
If only the claim is proved, the verdict stays `unknown`, the exit status stays 3, and the reason names the rules for which it is open whether they always give a value.

"Every input" is meant literally in the second part.
It takes in what the rule reads without being handed it, such as a section `GIVEN`, and a record whose `month` is 13, if its type is a plain NUMBER.
A rule that fails there is not used as one that always gives a value, but the assertion can still be proved, where its premises rule such a month out: the third part then has to show it.
A rule's question uses only what was proved of the rules it calls, and what is proved of a rule is not asked again in a run, however many assertions read it.

All of this takes up to `--timeout` once more for each solver.

### What the spot check tries

Each input, and each field of a record, has a list of the values it can take, and the sample points are made from those lists.
For a number the list is, in this order:

1. zero and a half;
2. the smallest and the largest number your rule writes, then the rest of the numbers written, in an order that spreads across their whole range, so that however few are tried, the ones tried are spread over it;
3. a third and a seventh either side of zero, and the other half;
4. the whole number either side of each number written, and a half either side of each;
5. the midpoint between each two neighbouring numbers written.

A number is tried as it is written: `5%` is tried at 5, and `0 MINUS 5` at 0 and 5, not at -5.
For a date the list is, in this order:

1. a leap day (29 February 2000) and a day of the year 0;
2. the dates your rule writes as `DATE_FROM_DMY` of three whole numbers, in an order that spreads across their whole range, and then the day before and the day after each of them, counted across the ends of months and years;
3. the days either side of the ends that a calendar gets wrong: 28 and 29 February of a leap year and 1 March after them, 28 February and 1 March of a year that is not one, 31 December and 1 January, the years 1900 (not a leap year) and 2000 (one), and years at or before zero.

These are the values of an input that is a date, or a field that is one.
A date that a rule computes from a number input takes whatever value that number's list gives it.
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

### When the assertion has premises

An assertion of the form `IF premises THEN claim ELSE TRUE`, or `premises IMPLIES claim`, is TRUE at every point where its premises are not met, whatever the claim says.
A sample point there checks nothing about the claim.
So for an assertion whose outermost form is one of those two, `l4 prove` also counts the sample points at which the premises hold, and the `proved` line says how many did:

```
  proved   vacuous.l4:20:1-56  #ASSERT (age GREATER THAN 18) IMPLIES (age GREATER THAN 10)  (the evaluator agreed at 18 sample points, 2 of them where the premises hold)
```

When the premises held at none of them, the solver is asked one more question, whether any input meets the premises at all, and the line says what it answered:

- **No input meets them.** The proof is _vacuous_: the assertion holds only because its premises never do, so it says nothing about the claim, and two readings of a rule that plainly differ can both pass this way.
  The verdict is still `proved`, and the exit status is 0, as for any proof, because that is what the assertion means; the line is marked so that you can see it:

  ```
    proved   vacuous.l4:14:1-89  #ASSERT IF (premises OF age) THEN ((age GREATER THAN 100) EQUALS (age LESS THAN 5)) ELSE TRUE  (vacuous: no input satisfies the premises, z3 found; none of the 30 sample points met them)
  ```

  Here `premises` asks for an age that is at least 18 and less than 10, and the two readings after `THEN` differ at every age but those from 5 to 100.
  The coverage line counts such proofs, as in `5 proved (2 vacuous)`.

- **Some input meets them, but no sample point did.** The line says `the spot check reached no point where the premises hold` instead of saying that the evaluator agreed.
  The solver's answer comes with an input at which the premises hold, and that input is checked as a counterexample is: the evaluator must agree that the premises hold there, and is then asked about the whole assertion there (any input the premises do not read takes its first sample value).
  When it says TRUE, the line says that the claim was checked at one point where the premises hold:

  ```
    proved   vacuous.l4:23:1-66  #ASSERT ((age TIMES 3) EQUALS (1 DIVIDED BY 5)) IMPLIES (age LESS THAN 1)  (the spot check reached no point where the premises hold: none of the 18 sample points met them; z3 found one that does, at age = 1 DIVIDED BY 15, and the evaluator agreed there, so the claim was checked at one point where the premises hold)
  ```

  When the evaluator says the premises do not hold at the solver's input, or that the assertion is FALSE or raises there, the line is an `ENCODING DEFECT`, exit status 4, as for a disagreement over the assertion's own answer.
  When the evaluator stops at a limit there, or the input cannot be given to it (an irrational number, say), the line says the claim was not checked there, and why.

- **No solver can say.** The line says `the spot check reached no point where the premises hold`, and that whether any input meets them is not known, with each solver's reason.

The question goes to the solvers in the same order as the assertion did, with the same `--timeout`.
Output from a solver that cannot be read counts as no answer to it, since no verdict rests on it.
`--emit-smt` writes it beside the assertion's own script (below), and `--json` gives its SHA-256.

An assertion the evaluator decides by itself, with no solver, is marked the same way when it has premises and the evaluator finds them FALSE: `#ASSERT IF 1 GREATER THAN 2 THEN age EQUALS 1 ELSE TRUE` is `decided`, `by evaluation: assertion satisfied, vacuously: its premises are FALSE`, and the coverage line counts it, as in `1 decided by evaluation (1 vacuous)`.

Only the outermost form of the assertion is read for premises, and only those two forms.
An implication under an `AND`, or in the body of a rule the assertion calls (`` #ASSERT `the policy is consistent` ``, say), has premises `l4 prove` does not look for, and its line reads as any other proof's.
The same goes for the forms that mean the same as an implication but are written otherwise, such as `IF p THEN TRUE ELSE q` (whose premise is `NOT p`) and `NOT p OR q`: their premises are not looked for either.
To have its premises checked, write the implication in the `#ASSERT` itself, as `p IMPLIES q` or `IF p THEN q ELSE TRUE`.
(This scope is decided by Claude 2026-12-14, pending Meng's review.)

### Two solvers

z3 is asked first, about every assertion sent to a solver.
cvc5 is asked only about an assertion z3 gave no answer to: z3 ran out of time, could not be started, crashed, ran out of memory, or said itself that it does not know.
Where z3 answered, cvc5 is not asked, and the report is what it would have been without cvc5.
A z3 that starts and then prints something `l4 prove` cannot read is not taken to have given no answer: that is an `ENCODING DEFECT`, as it was before there was a second solver, and cvc5 is not asked.
A z3 that crashes, is killed, stops with a status other than 0 and 1, prints nothing, or runs out of memory has given no answer, as one that runs out of time has, whatever it printed first (`sat` and then a crash is not a `sat`): its row says what the exit status was, and cvc5 is asked next.
cvc5's exit statuses have not been measured, so cvc5's output is read whatever its status; it has given no answer when it prints nothing, prints what cannot be read, says unknown, or runs out of memory.
z3 is started with a limit of 2048 MB of memory, and an assertion that needs more is `unknown`, with "the solver ran out of memory" as the reason, unless cvc5, which is asked next, answers or a trial of values refutes it; cvc5's memory is not limited by `l4 prove`, and the question that used up z3's memory is the very one it gets.
To give z3 another limit, set `Z3_MEMORY_MB` to a number of megabytes; every `l4` command that starts z3 reads it, and so does the L4 language server in VS Code.

On macOS and Linux, a solver ends when the `l4 prove` that started it does: when the time is up, on Ctrl-C, when an editor or a CI job stops `l4`, and when its terminal is closed.
So does a solver started by a script that you named in `Z3_EXE`, `CVC5_EXE` or `AXEYUM_EXE`, unless the script runs it in a process group of its own, as `timeout` does.
If `l4` is killed outright (SIGKILL), or is stopped by another program on Windows, it cannot end the solver; z3 and cvc5 then stop by themselves two seconds after `--timeout`.
In VS Code, the L4 language server ends its solver in the same cases, and when you quit the editor.

cvc5 is given exactly the script z3 was given, and the same time: `--timeout` is the time each solver gets for each assertion, so an assertion neither solver can settle takes up to twice that, up to as long as one solver again for the trial of values ([above](#every-answer-is-checked-twice)), and up to twice that where it is asked in parts ([above](#when-it-is-asked-in-parts)).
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

When neither settles an assertion, and a trial of values does not refute it, the verdict is `unknown`, with z3's reason first and then cvc5's.
In outline, for an assertion on line 12 of a file `rules.l4` (the name, the position and the elided assertion are made up; the two reason lines are what `l4 prove` prints):

```
  unknown  rules.l4:12:1-60  #ASSERT …
      timeout after 10s
      cvc5, asked next, gave no answer either: timeout after 10s
```

Without cvc5 installed, an assertion z3 gave no answer to is `unknown`, unless a trial of values refutes it, and one line at the end says how many were not retried, so you know that installing cvc5 might help.
If z3 answered everything, that line is not printed.

Output from cvc5 that `l4 prove` cannot read counts as no answer, so a cvc5 that prints something unexpected leaves an `unknown` as it was rather than turning it into a failure.
An answer from cvc5 that the evaluator disagrees with is still an `ENCODING DEFECT`, as one from z3 is.
An answer from cvc5 that cannot be checked settles nothing: a counterexample with a value that is not a rational number, say (see the limits below).
Its row gives that reason, and then what cvc5 said, as in `cvc5 said sat after z3 gave no answer: timeout after 10s`.

`--solver` chooses the solvers and the order to ask them in:

| you write                   | what is asked                                               |
| --------------------------- | ----------------------------------------------------------- |
| nothing                     | z3, then cvc5 where z3 gave no answer, if cvc5 is installed |
| `--solver z3`               | z3 alone, as before there was a second solver               |
| `--solver cvc5`             | cvc5 alone; z3 need not be installed                        |
| `--solver cvc5 --solver z3` | cvc5 first, then z3 where cvc5 gave no answer               |
| `--solver axeyum`           | Axeyum alone, an experiment (below)                         |

A solver you name with `--solver` must be found, or the run stops with exit status 1; only the cvc5 of the first row is optional.
Whichever solver is asked first is held to the strict reading: output from it that `l4 prove` cannot read is an `ENCODING DEFECT`.
Only the solver asked second gets the leniency above, so with `--solver cvc5` alone, cvc5 is read as strictly as z3 is by default.

### An experimental solver: Axeyum

[Axeyum](https://github.com/mjbommar/axeyum) is a newer solver that can also run inside a web page, which z3 as `l4 prove` uses it cannot.
Support for it is an experiment, and `l4 prove` asks it only when you name it.
At the commit it was tested with (b7cecdf420, in December 2026) it left more of L4's assertions `unknown` than z3 did, and never gave the opposite answer to z3's.

It does not come with `l4`.
[The experiment's README](https://github.com/legalese/l4-ide/blob/unstable/experiments/axeyum/README.md) has the figures, and says how to build Axeyum together with a small program around it that says more about each answer.
Set `AXEYUM_EXE` to that program, or put it on your `PATH`, and then:

```
l4 prove --solver axeyum FILE.l4
```

Two things differ from the other solvers:

- **The question is put in another form.**
  `l4 prove` writes its questions with every number a decimal, which suits z3.
  Axeyum settles more of them when they are about whole numbers, so for Axeyum `l4 prove` rewrites each question into an equivalent one over whole numbers before asking, and turns the answer back.
  Where a claim gives an input one value, such as the date a notice is given, it puts that value in and works out what follows from it.
  Sometimes nothing is then left to search for, and the proof rests on L4's own arithmetic.
  It asks two others first: a narrower one, about everyday values only, from which it takes a counterexample but never a proof, and a wider one, in which a whole number may be a fraction, from which it takes a proof but never a counterexample.
  `--timeout` covers all three together; with 2 seconds the wider one is left out, and with 1 only the full question is asked.
  As a precaution, if Axeyum ever contradicted itself between them, or its own checker rejected its proof of the wider one, a later proof would not count: the verdict would be `unknown`, and the row would say why.
  Neither has happened on any question tried so far.
  A question that cannot be rewritten, because it is too large or about a type that holds itself (a tree of trees), is sent as it is, and then too only a counterexample counts: if Axeyum finds that there is none, the verdict is `unknown`, and the row says why.
  With `--solver axeyum`, `--emit-smt` writes the rewritten questions as well, in files ending `-axeyum-whole.smt2`, `-axeyum-everyday.smt2` and `-axeyum-wider.smt2`.
  In `--json`, `smt_sha256` is the hash of the question before it was rewritten.
- **The report has more to say about a proof.**
  Lines under a verdict say whether the question was rewritten, and whether Axeyum's own checker accepted a certificate for the proof.
  `l4 prove` asks z3 for no certificate, so this is more than it can say of a proof by z3.
  Where there is none, the proof rests on Axeyum's search, as a proof by z3 rests on z3's.
  One reason is the limit of 2048 MB of memory, which `l4 prove` gives that program as it does z3: making a certificate can take more, and the proof is then given without it.

Everything else is the same.
In particular, L4's own evaluator still runs every counterexample, and still tries every proof at sample points.

#### Axeyum in VS Code

The setting `jl4.prove.solver` chooses the solver for the editor's proofs: the hover on an `#ASSERT`, a tracked one in the Inspector, and the proofs that Legalese AI asks for.

| `jl4.prove.solver` | what is asked                                                     |
| ------------------ | ----------------------------------------------------------------- |
| `default`          | z3, then cvc5 if you have it, as `l4 prove` does                  |
| `axeyum`           | Axeyum alone, as `l4 prove --solver axeyum` does; z3 is not asked |

To try Axeyum:

1. Build the program that [the experiment's README](https://github.com/legalese/l4-ide/blob/unstable/experiments/axeyum/README.md) describes.
2. Put it on your `PATH`, or set `AXEYUM_EXE` to it, in the environment that VS Code starts with, and start VS Code again.
3. In your user settings, set `jl4.prove.solver` to `axeyum`.
   What a workspace's settings say of it is ignored.

In a remote window (over SSH, in WSL or in a container), the program has to be on the remote machine, and the setting in the **Remote** tab of your settings.

From then on the editor asks Axeyum, and says with each verdict that it is an experimental solver.
When you change the setting, what the Inspector shows of your open files is asked again.
Where Axeyum is not found, the assertion is undecided, and the verdict says so.
Where Axeyum gives no answer, the verdict says why, and the assertion is undecided unless a trial of values refutes it.
No other solver is asked in its place: for z3's answer, set `jl4.prove.solver` back to `default`.

A hover or a tracked assertion can take up to six seconds with Axeyum, instead of two and five, because Axeyum is asked up to three questions about one assertion.
The editor does not keep its answers, as it does z3's, so a tracked assertion is asked again after every edit.
`l4 prove --solver axeyum` gives it more time, and so can settle an assertion that the editor leaves undecided.

`l4 coverage`, and the same analysis in the editor, ask z3 whatever this setting says.

### Exit status

| status | meaning                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| ------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0      | nothing was refuted, unknown or in defect: every assertion sent to the solver was proved, and every one the evaluator decided came out TRUE or was a `REFUSE`, the rule's own answer, on which `l4 run` also exits 0                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| 1      | the file did not check, an option was wrong, z3 or a solver named with `--solver` could not be found or run, `Z3_EXE`, `CVC5_EXE` or `AXEYUM_EXE` names a file that does not exist, `Z3_MEMORY_MB` is not a whole number of megabytes from 1 to 1048576, or an evaluation other than a trial's went past `--eval-timeout` or `--max-eval-memory-mb` (the run stops there, after printing the report, in which every assertion the solver answered is unknown, those before the stop included, because the evaluator's check of the solver's answer runs after every evaluation; one whose question the solver rejected is still an encoding defect, and the status is 1 even then) |
| 2      | at least one assertion was refuted, or the evaluator itself found one FALSE or saw it raise                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| 3      | at least one assertion is unknown, and none of the above                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| 4      | an encoding defect (outranks 2 and 3, but not 1: a run stopped at an evaluation limit exits 1)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |

### Machine-readable output: `--json`

`l4 prove FILE --json` prints, in place of the report, one JSON object a line, one for each `#ASSERT` of the file, in the order of the file.
The exit status is the one the report would have had.
An `#ASSERT REFUSED` is not attempted and has no record, so a file whose only assertions are of that kind prints nothing.
The last lines of the report (coverage, what was not attempted, the solvers' versions) are not printed.
Errors that stop the run (a file that does not check, a solver that cannot be found) are printed on standard error as before, with no JSON.
`--emit-smt` takes precedence: with both, the scripts are written and no solver is run.

Each object has these keys, every one of them present, with `null` where it does not apply:

| key          | value                                                                                                                                                                                                      |
| ------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `file`       | the file as given on the command line                                                                                                                                                                      |
| `line`       | the line of the `#ASSERT`, counted from 1                                                                                                                                                                  |
| `column`     | its first column, counted from 1                                                                                                                                                                           |
| `end_line`   | the line it ends on                                                                                                                                                                                        |
| `end_column` | the column it ends on                                                                                                                                                                                      |
| `assert`     | the assertion, on one line                                                                                                                                                                                 |
| `verdict`    | `"proved"`, `"vacuous"` (proved, and no input satisfies the premises), `"refuted"`, `"unknown"`, `"encoding defect"`, or `"decided"` (not an obligation: the evaluator's own)                              |
| `solver`     | the solver that answered, `"z3"`, `"cvc5"` or `"axeyum"`; `null` when none did, or none was asked; a `refuted` assertion with `null` was refuted by trying values                                          |
| `no_answer`  | the solvers that gave no answer, or one that could not be used where a trial of values then refuted the assertion, in the order asked, each as `{"solver": …, "reason": …}`; `[]` when there were none     |
| `witness`    | for `refuted`, the counterexample: an array of inputs, in the order the report prints them (below)                                                                                                         |
| `reason`     | the row's explanation: why for `unknown` and `encoding defect`, what the evaluator said for `refuted` and `decided`, `"no input satisfies the premises"` for `vacuous`                                     |
| `fails`      | for `decided`, whether the evaluator's answer fails the file (FALSE, or an error); `null` otherwise                                                                                                        |
| `vacuous`    | `true` when the assertion holds only because its premises never do: a `vacuous` proof, or a `decided` assertion whose premises the evaluator found FALSE; `false` otherwise                                |
| `spot_check` | for `proved` and `vacuous`, `{"sampled": n, "guard_satisfied": k, "agreed": n}`: the points, those where the premises held (`null` for an assertion without premises), and those the evaluator agreed at   |
| `premises`   | for `proved` and `vacuous` with premises, `{"satisfiable": …, "solver": …, "smt_sha256": …, "reason": …, "witness": …, "checked": …}`, below; `null` otherwise                                             |
| `smt_sha256` | the SHA-256, in lower-case hexadecimal, of the UTF-8 text of the script sent to the solver, the same text `--emit-smt` writes (for Axeyum, before it is rewritten); `null` for an `#ASSERT` with no script |

Another key, `parts`, is an array where the verdict rests on questions asked in parts ([above](#when-it-is-asked-in-parts)), and `null` otherwise.
Each is `{"about": …, "smt_sha256": …, "proved": …}`, in the order asked: what it asks, in words, the hash of its script, and whether it was proved.
For an `unknown` assertion it shows which half is open.

One more key, `solver_notes`, appears only when a solver sent notes with its answer, as Axeyum does: an array of the lines the report prints under the verdict.
Where the notes are about the premises of a vacuous proof, they are in a `solver_notes` of `premises`.

Each input in `witness` is an object with these keys:

- `name`, the input's name as the rule writes it;
- `symbol`, the name the solver knew it by, as the script writes it, with SMT-LIB's bars (`"|l4_age|"`), which is different for every input of one script;
- `line` and `column`, where the input is declared (its section `GIVEN`), or `null` where that is not known;
- `value`, its value.

Two inputs can share a name, when an assertion reads a section `GIVEN` of each of two sections that both call it `age`, say; they are two entries, told apart by `symbol` and by where they are declared.

A `value` is typed:

- a true-or-false value is `true` or `false`;
- a number is an exact fraction in lowest terms, `{"num": 1, "den": 3}`, with the sign on `num`; a whole number has `"den": 1`; it is never a decimal;
  `num` and `den` are integers of any size, which some readers of JSON round: JavaScript's `JSON.parse` turns an integer larger than 2<sup>53</sup> into the nearest number it can hold, so read them with a parser that keeps big integers if your values can be that large;
- a date is `{"date": {"day": 4, "month": 7, "year": 2027}}`: its three parts are whole numbers, plain JSON integers and not fractions, and the year can be zero or negative;
- a record or an option of a choice is `{"constructor": "Pair", "fields": {"share": …, "paid": …}}`, its fields by name, each typed the same way; an option with no fields has no `fields` key; a `JUST` has no field name to give, so its `fields` is a list of its one value, `{"constructor": "JUST", "fields": [{"num": 2, "den": 1}]}`, and `NOTHING` has no `fields` key.

In `premises`, `satisfiable` is `true` when the premises held at a sample point (then the other keys are `null`) or a solver found that some input satisfies them, `false` when a solver found that none does, and `null` when no solver could say.
`smt_sha256` is the hash of the question asked about them, the same text `--emit-smt` writes to the `-premises` file.
`witness` is the solver's input at which they hold, as in the record's own `witness`, with any input the premises do not read at its first sample value.
`checked` is `true` when the evaluator agreed that the assertion is TRUE there, `false` when it was not checked there, and `null` when no such input was found; `reason` says why it was not checked, or why no solver could say.
In `spot_check`, `sampled` and `agreed` are equal, because a proof the evaluator disagrees with at a point is an encoding defect and has no `spot_check`.

This is the record for the vacuous assertion above, which is one line in the output, broken here at its keys:

```
{"assert":"IF (premises OF age) THEN ((age GREATER THAN 100) EQUALS (age LESS THAN 5)) ELSE TRUE",
 "column":1,"end_column":89,"end_line":14,"fails":null,"file":"vacuous.l4","line":14,"no_answer":[],
 "premises":{"checked":null,"reason":null,"satisfiable":false,
             "smt_sha256":"e6119760107634dcd6ad2efbd66c78359a54156dd9ad4678278117117874945c","solver":"z3",
             "witness":null},
 "reason":"no input satisfies the premises",
 "smt_sha256":"0558c2a6f76688956364373bd54c1ffdb5acb95de0ac6fa0d881fb5d4ed05278","solver":"z3",
 "spot_check":{"agreed":30,"guard_satisfied":0,"sampled":30},"vacuous":true,"verdict":"vacuous","witness":null}
```

And this is a counterexample with exact values, for `#ASSERT NOT (p's share TIMES 7 EQUALS 2 AND p's paid)` over a section `GIVEN` `p`, declared on line 11, of a record type `Pair` with a NUMBER `share` and a BOOLEAN `paid`; only the `witness` key is shown:

```
"witness":[{"column":11,"line":11,"name":"p","symbol":"|l4_p|",
            "value":{"constructor":"Pair","fields":{"paid":true,"share":{"den":7,"num":2}}}}]
```

Keys are printed in alphabetical order; read them by name, not by position.

### Seeing what was sent to the solver

`l4 prove FILE --emit-smt DIR` writes the formula for each assertion to `DIR`, one `.smt2` file each, and stops without running a solver.
Each file is named after the source file and the assertion's line and column (`refunds-8-1.smt2`), starts with a comment naming the assertion's position, and is the same text, byte for byte, that `l4 prove` gives each solver when it does run one, so any other solver can be given exactly the same question.
For an assertion with premises ([above](#when-the-assertion-has-premises)), a second file, `refunds-8-1-premises.smt2`, holds the question whether they can hold, which a run asks only when no sample point meets them, and is likewise the text it sends; the last line counts the two kinds apart (`5 obligation script(s) and 4 premises script(s) written`).
Where an assertion can be asked in parts ([above](#when-it-is-asked-in-parts)), the parts are in the folder `parts` inside `DIR`, numbered in the order they are asked (`refunds-8-1-01.smt2`), and each says at its head what it asks.
They are what a run sends if it asks them and each rule's question is proved; where one is not, those after it say more.
The name carries only the file's base name, so give each source file its own `DIR`: a second run over another `refunds.l4` would overwrite the first run's files.
Within one run, two scripts that would land on one name stop the run with an error and write neither.
The files are standard SMT-LIB2, the solvers' common text format, so any SMT-LIB2 solver can read them; every name from your file is prefixed (`|l4_price|`), so none can collide with a name the solver reserves for itself, such as `pi`.
Choice names are spelled in letters, digits and a few marks only, and so are record type names where they build a record, because cvc5 1.1.2 cannot read a quoted name in the question of which choice a value holds: `` `pale blue` `` appears as `l4C_pale_u20_blue`, with the space as its character code in hexadecimal, and when two types each have a choice called `red`, one of them appears as `l4C_red_2`.

## Dates

`l4 prove` reasons about dates as L4 has them: days of the Gregorian calendar, in every year.
L4 takes any whole number as a year, so 1 January of the year 0, of the year -5000 and of the year 100000 are all dates, and `l4 prove` assumes no first year and no last one.
So an assertion that is false only before the year 1 is refuted, with a date in the year 0 or earlier as the counterexample:

```l4
§ `Years`
    GIVEN d IS A DATE

#ASSERT DATE_YEAR d AT LEAST 1
```

Every date that `l4 prove` picks as an input is a real one: a month from 1 to 12, a day that month has in that year, and 29 February only in a leap year (the Gregorian rule: 4 divides the year and 100 does not, or 400 does; years before 0 follow the same rule).
That holds for a date that is a section `GIVEN`, for a date held in a record however deep, and for a date held in an option of a choice.
It never offers 30 February as a counterexample; if its solver ever did, the line would say `ENCODING DEFECT` and not `refuted`.

**What it proves and refutes.**

- `EQUALS` of two dates, and their order (`AT LEAST`, `AT MOST`, `LESS THAN`, `GREATER THAN`).
  Two dates compare by year, then month, then day.
  The order needs `IMPORT daydate`, as it does for `l4 run`: the comparisons of dates are `daydate`'s.
- `DATE_DAY`, `DATE_MONTH`, `DATE_YEAR` and `DATE_FROM_DMY`.
- Rules built from those, including the rules of `daydate`: `` `add months` ``, `` `add years` ``, `` `the later of` ``, `` `the earlier of` ``, `` `is leap year` `` and `` `Days in month` ``, so an assertion about a deadline "18 months after" a date can be proved for every date.
- Day numbers, and the rules built on them: `Date`, `YMD`, a date plus some days, the days between two dates (see below).

`DATE_FROM_DMY` makes a date only from three whole numbers that make one.
30 February, a day 0, a month 13, and a day, month or year that is a fraction all stop L4 with an error, and a point where it stops counts against an assertion, as every error does.
So `DATE_YEAR (DATE_FROM_DMY 1 1 y) EQUALS y` is refuted at `y = 0.5`, and the line says that the assertion raises there; `ISINTEGER y IMPLIES …` is proved.

Two statutes make complete examples, both in L4's own tests: the next Fourth of July after a State's admission, in 4 U.S.C. § 2 ([dates-s2.l4](../../../jl4/tests-cli/fixtures/prove/dates-s2.l4)), and the later of two periods' ends, in 4 U.S.C. § 120(b) ([dates-s120.l4](../../../jl4/tests-cli/fixtures/prove/dates-s120.l4)).
In the second, "a day is within the period whether or not `until` includes the last day" is refuted, on the last day, and "adding 18 months never moves a date earlier" is proved.

**Day numbers.**
A day number counts days from a fixed day: `DATE_SERIAL` of 1 January 1970 is 719527, of 1 January of the year 0 is -1.
`l4 prove` computes them as `l4 run` does, in any year, and where the two differ it says so: `l4 run` stops at a recursion depth in `Date`, which `l4 prove` does not (below the list).
So these are proved or refuted over every date:

- `DATE_SERIAL` and `DATE_FROM_SERIAL`, which floors its number (`DATE_FROM_SERIAL 719527.5` is 1 January 1970);
- the days between two dates (`a MINUS b`), the date some days after or before another (`a PLUS 3`, `a MINUS n`), `Day` and `the day after`;
- `Date day month year`, which rolls, forward and back, as `l4 run` does (`Date 31 4 2023` is 1 May 2023, month 13 is January of the next year, and month 0 is December of the year before), and `YMD year month day`;
- a rule of your own around `DATE_FROM_SERIAL`, called at any number of different arguments in one assertion.

```l4
IMPORT daydate

§ `A deadline`
    GIVEN start IS A DATE
          days IS A NUMBER

-- proved for every date and every whole number of days
#ASSERT ISINTEGER days IMPLIES (start PLUS days) MINUS start EQUALS days
```

The exception is `Date`.
`l4 run` evaluates the library's `Date` by a rule that calls itself once for each month, and stops at a recursion depth of about a million: `Date 1 100000 2020` evaluates, and `Date 1 1000000 2020` stops with `Stack overflow: Recursion depth of 1000000 exceeded`.
`l4 prove` reads `Date` for every month, and does not count that stop as a counterexample.
A claim that holds at every month is proved, the months the evaluator cannot count to among them, and the evaluator's own check of the proof is made at months it can ([dates-big-month.l4](../../../jl4/tests-cli/fixtures/prove/dates-big-month.l4)).
A claim that is false only at such a month is `unknown`, saying that the evaluator stopped at a limit there, and is never a refutation, because the evaluator could not confirm it.

Each of these has at least one case checked against `l4 run` ([dates-day-numbers.l4](../../../jl4/tests-cli/fixtures/prove/dates-day-numbers.l4)): the inputs are pinned to one point, the value the evaluator gives there is proved, and that value plus one is refuted with the evaluator agreeing at the counterexample.
The cases include 1 January 1970, the year 0 and a year before it, 29 February, a fractional day number, `the day after`, and a rule of your own around `DATE_FROM_SERIAL` called at two day numbers in one claim.
Where the evaluator raises (30 February; a year that is a fraction; a division by zero) a claim is refuted with the evaluator agreeing that it raises, and where `YMD` refuses it is `unknown`; the four cases that raise and the two that `YMD` refuses have no value plus one, since there is no value.
Day arithmetic is where a solver is slowest.
What follows are measurements of particular claims, made on 2026-12-18 on the scripts that `l4 prove --emit-smt` writes, with z3 4.8.12 (the one Ubuntu 24.04 packages) and z3 4.16.0, in seconds of CPU time on a busy machine: they are not a rule about which claims settle.
Every claim in the date files of `l4 prove`'s own tests (180 of them) settled on both, each in under 3 seconds (under 0.6 on z3 4.8.12), and the two day-number files among them ([dates-day-numbers.l4](../../../jl4/tests-cli/fixtures/prove/dates-day-numbers.l4) and [dates-day-arithmetic.l4](../../../jl4/tests-cli/fixtures/prove/dates-day-arithmetic.l4)) gave the same verdicts on z3 4.13.0 and 4.8.9 too.
A claim a solver does not settle within `--timeout` is `unknown (timeout after 10s)`, unless a trial of values refutes it or it is proved in parts, and never a wrong answer.
These did not settle at the default 10 seconds:

- refutations over a day count or a date that is itself an input, such as `(a PLUS n) MINUS a` being at most 29 for every `n` from 0 to 30: z3 4.8.12 gave no answer in 20 seconds to each of five such claims, and z3 4.16.0 refuted each in under a second;
- proofs over a date that is an input, four of eight of them with a day count that is an input too: z3 4.8.12 settled three of the eight in 20 seconds, and z3 4.16.0 settled seven in 60, one of them (`(ISINTEGER n) IMPLIES (a PLUS n) MINUS n EQUALS a`) in about 11 seconds and so not at the default, and gave no answer in 60 to `DATE_MONTH (a PLUS 31) EQUALS DATE_MONTH a IMPLIES FALSE`, where the count is the number 31;
- a proof about a day count that is twice an input, `(ISINTEGER n) IMPLIES (a PLUS (n TIMES 2)) MINUS a EQUALS n TIMES 2`, and the same with `n PLUS n`: no answer in 60 seconds on either solver, where the same claim with `n` or with `n PLUS 1` settled at once, and the reason for it was not investigated;
- the proof that 28 February plus a day is in February only in a leap year, for any year: no answer on z3 4.8.12 in 20 seconds, nor on z3 4.16.0 in 60.

What settled, in the same measurements, where the claim above did not:

- the refutation with the date pinned (and the count a whole number from 0 to 30, or pinned too): 0.2 seconds on z3 4.8.12; with only the count pinned and the date free it gave no answer there in 20 seconds (at 60 it settled in one run, after 48 seconds of CPU, and in an independent review it gave none), though z3 4.16.0 settled it in 0.05;
- the refutation of the opposite of the 28 February claim, the same premises with `IMPLIES NOT is leap year`: under 0.6 seconds on both, which shows there is a leap year with those premises and does not stand for the proof;
- cvc5 1.4.2, asked alone with `--solver cvc5` (it is asked next, where z3 gave no answer, if it is installed: see below): the 28 February proof, with the refutation beside it, in 2.5 seconds of wall-clock time (1.6 of CPU), and five of the eight proofs above in 60 seconds, but no answer to `(a PLUS n) MINUS n EQUALS a`, to `(a PLUS n) PLUS m EQUALS a PLUS (n PLUS m)` or to the month claim.

A longer `--timeout` is not a dependable remedy: at 60 seconds it did not settle the 28 February proof or the month claim on z3 4.16.0, and the one claim it settled on z3 4.8.12 (the count pinned alone) took 48 seconds of CPU in one run and gave no answer in another.

**A rule that refuses.**
A `REFUSE` is a rule's own answer, neither true nor false (see [REFUSE](../../reference/control-flow/REFUSE.md)), and `l4 prove` reads one that a claim reaches as a point at which the claim is not decided.
`YMD` refuses a day, month and year that make no date, as `YMD 2023 2 29` does, and so can a rule of your own, in each of these positions: as its whole answer, in a branch of `IF`, `BRANCH` or `CONSIDER`, in a `WHERE` or `LET` name that the rule uses, in an operand, in an argument or in a field of a record; over a number, a true-or-false value, a date, a choice or a record; in the file you are proving or in one you import ([refuse-positions](../../../jl4/tests-cli/fixtures/prove/refuse-positions.l4), [refuse-sorts](../../../jl4/tests-cli/fixtures/prove/refuse-sorts.l4), [refuse-imported](../../../jl4/tests-cli/fixtures/prove/refuse-imported/numbers.l4)).
A point at which the evaluator refuses is not reported as a counterexample, and a claim that reaches one is not proved.
A claim that holds wherever nothing refuses, and says nothing of where something does, is `unknown`, and the line says at which values and quotes the rule's own sentence.
Add the premises that keep the claim away from the refusal and it is proved or refuted as any other.
A claim that is also false at a point that refuses nothing can still be refuted there, because the solver's counterexample is one point, and it may be a point that does not refuse.
A refusal in a branch that is not taken, in the second operand of `AND`, `OR` or `IMPLIES` where the first settles the answer, or in a `WHERE` or `LET` name that nothing uses, does not count; a refusal in a field of a record that a rule returns or is given is the limit below.
A `REFUSE` has no type of its own: `l4 prove` takes it from the position it is in (the other arm of an `IF`, an operand, a parameter it is passed to, a field it fills, a declared type are examples).
Where nothing there says it, as for an occurrence of a name that is a `REFUSE` and is compared there only with itself or with `NOTHING`, it is refused by name, as `unknown`, whatever other occurrences of the same name say.
A `CONSIDER` whose subject has no type yet and that has a `NOTHING` or a `JUST` pattern is refused by name too, the reason naming the pattern and not the subject.
Where an `IF`, a `BRANCH` or a `CONSIDER` has a `REFUSE` anywhere in one of its arms (the whole arm, or a field of the record it builds) or in a local an arm names, and its arms are otherwise built in place by one constructor, the record is read field by field, as an `IF` of two such records is: a field that does not divide or refuse is proved where the claim keeps away from the refusal.
Where the `REFUSE` is reached through a rule the arm calls, or through a second local, a `BRANCH` or a `CONSIDER` does not see it there and reads the record whole (see Limits); an `IF` whose two arms are built in place by one constructor was read field by field in the case measured (a field that calls a rule that refuses).
What reaches the limit of a record read whole (see Limits) includes a record, or a `JUST`, whose field or payload can raise or refuse (a division, a `REFUSE`) and that is returned from a rule, passed to one or held in a field of another record, when the claim reads another field of it or only its head.
The solver counts the whole value as undefined, where `l4 run` reads only what the claim reads.
Where the claim does not keep away from the point at which that part raises or refuses, the line is an `ENCODING DEFECT` (exit status 4) where the evaluator says the claim holds there, `refuted`, with a note, where it finds the claim false there, and `unknown` where it refuses there; where the claim's premises keep away from that point, it is `proved`.
Counting more points as undefined than L4 does can cost you a verdict, and does not by itself make a claim `proved`.
Two examples that reach it are `isJust (JUST (1 DIVIDED BY n))` and a rule that returns `JUST (x DIVIDED BY y)` compared with `NOTHING`, since `l4 run` never reads the payload ([record-read-whole](../../../jl4/tests-cli/fixtures/prove/record-read-whole.l4)).
The same already happened, before `REFUSE` was read, for `1 DIVIDED BY n` in a field of a record that a rule returns.

**What it refuses, by name.**

- the clock, `TODAY`, and `RULES EFFECTIVE DATE`;
- text read as a date (`DATEVALUE`) and the ledger's questions about a period of time (`EVER BETWEEN`, `ALWAYS BETWEEN`, `WHEN LAST`, `WHEN NEXT`, `VALUE AT`);
- the types `TIME` and `DATETIME`;
- a date held in a type that contains itself;
- `` `Months since year start to days` `` called on its own, and a `Date` that reaches it without being the library's (below).

**A `Date` that is not the library's.**
`Date` counts the days before a month with a rule, `` `Months since year start to days` ``, that calls itself once for each month, which `l4 prove` does not follow.
So it reads `Date` in closed form only when `Date` and every definition it reaches are the five definitions of the library (the number versions of `Date`, `` `Months since year start to days` ``, `` `Days in month` ``, `` `is leap year` `` and `` `Months in a year` ``), and not by the name of the module.
Two things are compared.
The first is the printed text of each definition, with a natural-language annotation in square brackets (one with no `[`, backtick, double quote or backslash in it) and the white space between words left out; a name between backticks and a string between quotes are compared exactly, a bracket or a space in a name included.
The second is what every name in it stands for, because a section `GIVEN` or an `ASSUME` is in no printed text, and a reading written as the library writes it is the nearer name when a section `GIVEN` of that name is in scope: each name in a definition, the whole of it, must be one that the definition defines itself (its inputs and the names in its `WHERE`), or one of the five checked in turn, or one of a short fixed list of built-in names that the five use (`NUMBER`, `BOOLEAN`, `DATE`, `FLOOR`, `DATE_SERIAL`, `DATE_FROM_SERIAL`, `DATE_FROM_DMY` and the operators `PLUS`, `MINUS`, `TIMES`, `DIVIDED BY`, `MODULO`, `LESS THAN`, `OR`, `AND`, `NOT` and `EQUALS`), and it must be written as it is declared.
A name that stands for a section `GIVEN`, an `ASSUME`, a field of a record, a definition that is not one of the five, or any other built-in name is not accepted, whatever the text reads ([capturemonths.l4](../../../jl4/tests-cli/fixtures/prove/dates-own-daydate/capturemonths.l4) is a copy whose text is the library's and whose readings of `` `Months in a year` `` are a section `GIVEN`).
If all five pass both, `Date` is read in closed form, for every month.
If one does not, `Date` is not read as the library's but as it is written, like any rule of yours: where it still reaches `` `Months since year start to days` `` that is refused as a rule that calls itself, and where it does not (a `Date` that is `DATE_FROM_DMY day month year`, or a three-number `Date` of your own in a file with no `daydate`) it is read as written, and proved and refuted as the evaluator would say ([dates-own-daydate](../../../jl4/tests-cli/fixtures/prove/dates-own-daydate/dmy.l4)).

**When the solver takes too long.**
A solver can run out of time on a question about months or day counts, though every date claim in the date files of `l4 prove`'s own tests settled on z3 4.8.12 (the one Ubuntu 24.04 packages) and on z3 4.16.0, none taking 3 seconds of CPU time (measured 2026-12-18), including `add months` with the number of months itself an input.
The day-number claims that did not settle, and what did, are listed under Day numbers above.
Where a solver has not answered in `--timeout` seconds (10 unless you say), the line is `unknown (timeout after 10s)`, or `refuted` if a trial of values finds that it fails, and `proved` only if it is proved in parts ([above](#when-it-is-asked-in-parts)).
Give it longer with `--timeout 60`; if cvc5 is installed it is asked next, with the same time.

## Types that take a parameter

**`MAYBE`.**
`l4 prove` reads `MAYBE` of any sort it reads: a number, a true-or-false value, a date, a choice, a record, and a `MAYBE` of one of those.
An input, a field of a record, a rule's answer or an argument can be one.
`NOTHING` and `JUST x` are read as the evaluator builds them, `CONSIDER` matches them (`WHEN NOTHING`, `WHEN JUST x`), and `EQUALS` compares two as `l4 run` does: the same constructor first, and then what it holds ([maybe.l4](../../../jl4/tests-cli/fixtures/prove/maybe.l4)).
A `MAYBE DATE` that is an input holds a real date wherever it holds one, as any date the solver chooses does.
A counterexample prints as L4, as `m = JUST OF 2` or `m = NOTHING`, and `l4 run` reproduces it.
A `CONSIDER` that has no branch for `NOTHING` is refuted at `NOTHING`, with the evaluator agreeing that it raises.
The spot check tries `NOTHING` and `JUST` of the values it tries for what the `MAYBE` holds, within the same limit of 64 points.

**A type of your own.**
A type you declare with parameters (`DECLARE Pair a b HAS first IS A a, second IS A b`, `DECLARE Option a IS ONE OF Absent, Present HAS held IS A a`) is read at each instance the file uses ([parametric.l4](../../../jl4/tests-cli/fixtures/prove/parametric.l4)).
A `Pair OF NUMBER, BOOLEAN` and a `Pair OF BOOLEAN, NUMBER` are two datatypes, each with fields of its own, and an instance can hold another (`Pair OF (Option OF NUMBER), (Pair OF NUMBER, NUMBER)`), a date, or itself (a `Tree OF NUMBER` whose branches are `Tree OF NUMBER`).
A constructor is read at the instance its arguments give.
A constructor with no fields (`Absent`) is read at the instance its position says: the other arm of an `IF`, the other side of an `EQUALS`, or the declared type of a rule, a parameter or a field.
Where nothing says (`Absent EQUALS Absent`, `JUST NOTHING` on its own) it is refused by name, as `unknown`, and so is a constructor whose arguments do not say a parameter and that has fields.
A type that holds an instance of itself with a bigger parameter at each step would have instances for ever, so a script that needs more than 128 instances of types with parameters is refused by name.

**A rule that is defined for any type.**
A rule that begins `GIVEN a IS A TYPE`, the prelude's `isJust` and `fromMaybe` among them, is read at each type a call gives it, as if it were written for that type ([polymorphic.l4](../../../jl4/tests-cli/fixtures/prove/polymorphic.l4)).
A call at two types is two rules in what is sent to the solver.
The types come from the arguments.
Where they do not say (`isNothing NOTHING`, or a parameter that only the answer holds) the call is refused by name, as `unknown`.
The prelude's functions over a list or text stay refused for the list or the text.

What `l4 prove` refuses here, by name, as `unknown`: a `JUST` whose contents do not show their own type (`JUST NOTHING`, a `JUST` of a `REFUSE`), wherever it stands and even beside a value that tells it, a `NOTHING` whose type it cannot tell from the position it is in, a `MAYBE` of a list or of text (for the list or the text), and a call whose types the arguments do not say.
A record or a `JUST` held in a `JUST`, or in a field of an instance, has the limit of any record held in a field of another record (see Limits).

## A worked example: a rebate that pays some people too much

New Zealand's rates rebate gives a ratepayer on a low income some of their council rates back.
A 2019 conference deck, "Multilateral Isomorphism in L4", encodes it in L4 and prints the rule in words.
The deck's rendering, with its spacing tidied, is:

> so much of the rates payable for that rating year in respect of the property as represents two-thirds of the amount by which those rates exceed 160.00 reduced by $1 for each $8 by which the ratepayer's income for the preceding tax year exceeded 25180.00, that last-mentioned amount being increased by 500.00 in respect of each person who was a dependant of the ratepayer; or 630.00, whichever amount is smaller

The rule is section 3(1) of the Rates Rebate Act 1973.
It was checked on 2026-12-23 against the text of the Act as at 1 July 2026 (`subjects/nz/rates-rebate-act-1973` in `legalese/commons`): two-thirds of the amount by which the rates exceed $160, reduced by $1 for each $8 by which the income exceeds a threshold that grows by $500 for each dependant, "whichever amount is smaller" than a maximum, and never more than the rates.
The Act does not say that a rebate cannot be below 0, so the outer `max 0` of the example is the deck's charts' reading and not the Act's.
The numbers are the deck's, of 2019, and are not today's: the Act as at 1 July 2026 has a threshold of $33,210 ($46,400 for a SuperGold Card cardholder) and a maximum of $830, and an Order in Council can change them.
With the Act's numbers in their place (checked on 2026-12-23 on copies of the two files) the solver's verdicts are the same, the buggy rule refuted twice and the fixed rule proved three times, and the figures that the two assertions decided by evaluation check change.
The example leaves out the rest of the Act (who is a dependant, what counts as income), so a rebate it computes is not what a council would pay.

The deck starts from code that had a bug, which it found by charting the rule's output.
You can see the bug in one clause of that wording: "reduced by $1 for each $8 by which the ratepayer's income ... _exceeded_ 25180.00".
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
  refuted  rates-rebate-buggy.l4:77:1-93  #ASSERT (rebate OF rates, income, dependants) AT MOST ((2 TIMES (`rates excess` OF rates)) DIVIDED BY 3)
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

- **What is in range.** True-or-false values, numbers (exactly, as fractions, never rounded), dates (in any year; see [Dates](#dates)), records and choices (`DECLARE … HAS` and `IS ONE OF`), `IF`, `BRANCH`, `CONSIDER`, the arithmetic and comparison operators, `MODULO`, `ROUND`, `FLOOR` and `CEILING` (all exact, with L4's own rounding: `ROUND` rounds a half to the even neighbour), local `WHERE` / `LET` names, and calls to other rules, in this file or one it imports, which are followed all the way down.
- **What is refused,** as `unknown (out of fragment: …)`: text (`STRING`), the clock and the types `TIME` and `DATETIME` (see [Dates](#dates)), lists, rules that call themselves, functions passed as values, local definitions with parameters, `SQRT`, `LN` and the other functions with irrational results, and obligations, permissions and the rest of the regulative layer.
- **A type that contains itself with no other form** (a record whose only way to be built is from another of itself, even as a field of another type) gives `unknown`, and the solver is not asked: the solver cannot represent such a type, so `l4 prove` does not try.
  L4 can build a value of such a type, lazily, so it is not a type without values, and a choice that has one in an arm is refused as a whole, though its other options could have been proved over.
- **A proof about a recursive type covers its finite values.**
  L4 can also build a value that refers to itself (`DECIDE ring IS Link 1 ring`, for a `Link` that holds the rest of the chain), and a proof does not cover it.
- **A question that is too large** is `unknown`, with "too large to send to a solver" as the reason.
  This is a backstop for a question whose full text would be enormous.
  What reaches it is a `CONSIDER` whose subject is itself a `CONSIDER`, written inline eight deep (six do not): each arm reads its subject again, and a subject written inline is written out each time.
  A chain of `WHERE` or `LET` names, each built from the one before and used more than once, `ROUND`s inside `ROUND`s, calls of a rule inside calls of it, and the comparison with `EQUALS` of two records that nest many levels deep and that rules return, are written down once or in one step, and did not reach it in the cases measured (a chain of 30 names, each the one before used twice, among them).
- **A record nested very deep** gives `unknown`.
  If the smallest value of its type has more than half a million parts (two fields at each of twenty levels, say), the evaluator cannot be asked to check a proof over it, so the proof is not given.
- **Only assertions.** It proves what you asserted. It does not, on its own, look for divisions that can divide by zero or `CONSIDER`s that miss a case anywhere else in the file.
- **Only this file's section `GIVEN`s.** An assertion that reads a section `GIVEN` declared in an imported file is `unknown`, because its counterexample could not be checked against the evaluator.
- **Only this file's assertions.** The `#ASSERT`s of imported files are not attempted, and neither are `#ASSERT REFUSED` lines.
- **Rules from other files are followed but not pre-checked.** A safety check that runs before the solver (for side effects and the like) sees only the file you named; when a proof relies on rules from an imported file, the report names them.
- **A counterexample that needs an irrational number** (for `x TIMES x EQUALS 2`, say) cannot be given as an L4 value, so the verdict is `unknown (model value not a rational: …)`, even though the assertion is refutable.
- **Arithmetic that multiplies two unknowns together** is harder for any solver; z3 often still decides it, cvc5 sometimes decides what z3 cannot, and when neither does, and no trial of values refutes it, the verdict is `unknown` with that reason.
- **Rounding down (`FLOOR`) across two unknown inputs can defeat z3, even for a true statement.**
  In the worked example above, "the buggy rebate never rises when income rises" is true.
  With z3 4.16.0 and no cvc5 installed, `l4 prove` reports it `unknown`, with the reason `timeout after 10s` at the default timeout and `timeout after 120s` with `--timeout 120`.
  cvc5 1.4.2 gives no answer in 120 seconds either, though [Two solvers](#two-solvers) above shows cvc5 proving a claim that z3 did not settle in 10 seconds, about a grant rounded to a whole number with `FLOOR`.
  With `--solver axeyum`, [an experiment](#an-experimental-solver-axeyum), it is proved in about 3 seconds (2026-12-23), because `l4 prove` puts it to Axeyum in a wider form that says less about whole numbers.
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
  Where a record is built by one constructor right where a field is read, compared with `EQUALS` or matched by a `CONSIDER`, `l4 prove` knows which parts are defined and does the same.
  Where it does not know, the record is treated as raising if any part of it would, even where L4 would never look at that part.
  That includes a record passed to another rule, returned by one, or held in a field of another record, and a `JUST` is one, whatever it holds: `isJust (JUST (1 DIVIDED BY n))` reaches it.
  It can include a record built inside the assertion by an `IF`, a `BRANCH` or a `CONSIDER` and read only in part, where its arms are not all built in place by one constructor (an arm that calls a rule is not).
  A `BRANCH` or a `CONSIDER` with no `REFUSE` anywhere in an arm, or in a local an arm names, is read whole in that way even where its arms are built in place by one constructor.
  An `IF`, a `BRANCH` or a `CONSIDER` with a `REFUSE` anywhere in an arm (the whole arm, or a field of the record it builds), or in a local an arm names, whose arms are otherwise built in place by one constructor, is read field by field.
  The list of shapes read whole is not complete: what decides it is whether `l4 prove` knows, at the place a field is read, which constructor built the record.
  Every counterexample is run through the evaluator, and the difference shows there.
  If the evaluator still says the assertion fails, the line is `refuted`, with a note that the solver counted it as raising an error.
  If the evaluator says the assertion holds, the line is an `ENCODING DEFECT`.
  If it refuses there, the line is `unknown`.
  Where the solver counted the assertion as undefined, the line says so, and this is the known case that the `ENCODING DEFECT` entry above means, if a record is read whole there.
  In each case it can cost you a verdict but cannot give you a wrong one.
