# Proving an assertion: `l4 prove`

A test checks a rule at the inputs someone thought to try.
A proof checks it at every input there is.
`l4 prove` turns some of your `#ASSERT` lines from tests into proofs, and when one is false it shows you an input that makes it false.

For a first walk through it, with VS Code, see [Prove an assertion for every input](../../tutorials/getting-started/proving-assertions.md).
This page says in more detail what an answer means and what it rests on.

## A proof, not a test

Suppose a rule says that a refund is never more than the price paid.
You write that down as an `#ASSERT`.
If the assertion names a price of 100, `l4 run` checks it at 100, and says nothing about the other prices.
The mistakes that matter are the ones at an input nobody wrote down: a boundary, a zero, two conditions that each looked harmless.

So write the assertion about _any_ price, by making the price a section `GIVEN`:

```l4
§ `Refunds`
    GIVEN price IS A NUMBER

GIVEN p IS A NUMBER
GIVETH A NUMBER
`refund for` p MEANS p TIMES 0.9

#ASSERT `refund for` price AT MOST price
```

`l4 run` cannot decide this one, because it has no price to calculate with: it says "assertion could not be evaluated".
`l4 prove` can:

```
  refuted   8:1   #ASSERT `refund for` price AT MOST price
                  counterexample: price = -0.5
                  the evaluator found this one: the assertion is FALSE there
```

For a negative price, nine tenths of it is more than the price.
Whether that matters is a question about the rule, and the counterexample is there for you to ask it.
A price is never negative, so say that in the claim:

```l4
#ASSERT price AT LEAST 0 IMPLIES `refund for` price AT MOST price
```

That one comes back `proved`.
An input that you declare with [`ASSUME`](../../reference/types/ASSUME.md) does the same job as a section `GIVEN`.

## Running it

Install [z3](https://github.com/Z3Prover/z3), a free solver (`brew install z3`, or a release from its repository), then:

```
l4 prove FILE.l4
```

A _solver_ is a program that is given conditions on numbers, dates and true-or-false values, and either finds values that satisfy them or shows that there are none.

`l4 prove` looks for z3 in `Z3_EXE` if you set it, then beside `l4` itself (the VS Code extension puts one there), then on your `PATH`, and never in the current folder.
If it needs a solver and finds none, it says so and stops.
Use z3 4.15.4 or newer, the version `l4` is tested with.
When an older z3 runs out of time, the report says so on its last line.
z3 is given at most 2048 MB of memory; `Z3_MEMORY_MB` sets another limit.

A second solver, [cvc5](https://github.com/cvc5/cvc5/releases), is optional.
Put it on your `PATH`, or set `CVC5_EXE` to it.
`l4 prove` asks it only where z3 gives no answer: z3 ran out of time or memory, crashed, or said that it does not know.
A line answered that way says so, and gives z3's reason.
Where z3 gave no answer and cvc5 is not there, the end of the report says how many questions were not tried again.
`--solver cvc5` uses cvc5 alone, and giving `--solver` twice sets the order.
A solver that you name, with `--solver`, `Z3_EXE` or `CVC5_EXE`, must be found, or the run stops.

## Which lines it answers

`l4 prove` takes every `#ASSERT` in the file.

- An assertion that reads an input (a section `GIVEN` or an `ASSUME`) is a claim about every value of that input.
  This is the kind that gets proved or refuted.
- An assertion that reads no input is only tested, as `l4 run` tests it, and listed with the answer.

In a claim about inputs, `TODAY`, `NOW` and `CURRENTTIME` can be any time, unless you pin one with `--fixed-now`; the file needs a `TIMEZONE IS` line for them.
An assertion with no input is tested at the time of the run.

The `#ASSERT` lines of imported files are not attempted.
Nor are `#ASSERT REFUSED` lines, which `l4 run` checks.
If part of a file has an error, that part, and whatever reads it, is left out and named at the top of the report, and the rest is still decided.

## Reading the verdicts

Each assertion gets one of these words.

For a claim about inputs:

| verdict   | what it means                                                                    |
| --------- | -------------------------------------------------------------------------------- |
| `proved`  | no value of what it reads makes it FALSE or makes it raise an error              |
| `refuted` | it fails, or raises an error, at the values shown                                |
| `partial` | it holds within limits that the line names, and the line shows a value past them |
| `unknown` | there is no verdict; the line gives the reasons, and often what to change        |
| `DEFECT`  | the solver and L4 disagree: a bug in `l4 prove`, not a fact about your rules     |

For an assertion that reads no input:

| verdict   | what it means                                       |
| --------- | --------------------------------------------------- |
| `holds`   | it is TRUE                                          |
| `fails`   | it is FALSE                                         |
| `error`   | working it out raises an error                      |
| `refused` | the rules [REFUSE](#rules-that-refuse) to answer it |

A counterexample is one case to try, not the only one.
Read it, do not only count it: the values can be odd ones.
Values are written as L4 writes them, except that a date is written in words, such as `29 February 2024`.
To try that one in an `#EVAL`, write `DATE_FROM_DMY 29 2 2024`.
Where two sections each declare an input with the same name, the counterexample tells them apart by their lines, as `age (line 2) = 18, age (line 11) = 0`.

If you see `DEFECT`, do not rely on that line, either way.
The other lines stand.
Please [report it](https://github.com/legalese/l4-ide/issues) with the file.

The last lines of the report count the verdicts and name the solver.

## How an answer is reached

The _evaluator_ is the part of L4 that works out answers, the same one `l4 run` uses.

1. The evaluator first works out the claim at up to 64 values of its inputs.
   If the claim fails at one of them, it is `refuted`, and the line says `the evaluator found this one`.
2. Otherwise the solver is asked whether any values at all make the claim false.
   If it finds some, the evaluator is run there, and the claim is `refuted` only if the evaluator agrees.
   The line then says `the evaluator agrees`.
3. If the solver finds that there are none, the claim is `proved`, but only if the evaluator also said TRUE at the values from step 1.
   Where it says otherwise, or where a rule refuses at one of them, the line is a `DEFECT`.
   Where it could not finish, because of a limit, the line is `unknown`.

The values tried are chosen to catch common mistakes: zero and a half, the numbers your rules write and their neighbours, both TRUE and FALSE, every option of a choice, the dates your rules write and the days beside them, leap days and the ends of months and years, and the texts your rules write.

This is a spot check on how `l4 prove` puts your rules to the solver.
The proof itself is the solver's.
A mistake of `l4 prove`'s that shows only at a value not tried would get past it.

Where the claim has a condition, the values of step 1 may all miss it.
So the solver is also asked for a value that meets the condition, and the evaluator works out the claim there too.
If no solver gives one, the line says that it is not known whether the condition can ever be TRUE.

Where no solver gives an answer, the line says at how many values the claim held.
That is not a proof.
One kind of claim is settled all the same, as `holds`: one that the evaluator finds TRUE without a value for its inputs, as `l4 run` does, because the answer never comes to them.

## A proof that says nothing

A claim can be true for a reason that has nothing to do with your rules.
`l4 prove` looks for this, and adds a line under `proved`.

```l4
§ `Fares`
    GIVEN age IS A NUMBER

GIVEN a IS A NUMBER
GIVETH A BOOLEAN
-- a drafting mistake: AND where OR was meant
`gets the concession` a MEANS a AT LEAST 65 AND a LESS THAN 18

GIVEN a IS A NUMBER
GIVETH A NUMBER
`fare for` a MEANS IF `gets the concession` a THEN 5 ELSE 10

#ASSERT (age AT LEAST 65 AND age LESS THAN 18) IMPLIES `fare for` age EQUALS 5
#ASSERT `gets the concession` age IMPLIES `fare for` age EQUALS 5
#ASSERT `fare for` age AT LEAST 0 OR `fare for` age LESS THAN 0
```

```
  proved    13:1  #ASSERT (age AT LEAST 65 AND age LESS THAN 18) IMPLIES `fare for` age EQUALS 5
                  its condition is never TRUE, so it says nothing about the rules
  proved    14:1  #ASSERT `gets the concession` age IMPLIES `fare for` age EQUALS 5
                  the rules never make its condition TRUE, so what comes after IMPLIES is not tested
  proved    15:1  #ASSERT `fare for` age AT LEAST 0 OR `fare for` age LESS THAN 0
                  it holds whatever the rules say, so it does not test them

  3 #ASSERTs: 3 proved, 2 of them say nothing about the rules
  solver: Z3 version 4.16.0
```

- Nobody is both over 65 and under 18, so the first claim says nothing about fares.
- The second claim passes because nobody ever gets the concession, so it tests nothing.
  That is the drafting mistake.
- The third would be true whatever `fare for` answered.

The claim still counts as `proved`, and the run still succeeds.
A script should read the reason beside the verdict ([below](#machine-readable-output---json)).

A condition is looked for when the assertion is written `p IMPLIES q` or `IF p THEN q ELSE TRUE`, as a whole.
The same condition written as `NOT p OR q`, placed under an `AND`, or hidden inside a rule that the assertion calls, gets no such line, and is not checked at a value of the solver's.
So write the condition in the `#ASSERT` itself.

Dates can also make a proof rest on a choice you did not notice: see [Dates](#dates).

## What it can read

`l4 prove` follows your rules, and the rules of the files you import, wherever the assertion calls them.
It reads `BOOLEAN`, `NUMBER` (exactly, never rounded), `DATE`, `TIME`, `DATETIME`, `STRING`, `MAYBE`, `LIST`, records and choices (yours too, including types that take a parameter), `IF`, `BRANCH`, `CONSIDER`, `WHERE` and `LET`.
A `DATETIME` that comes in is in the file's `TIMEZONE`, or in UTC if there is none.
A `TIME` that comes in need not be within one day, and it can be a leap second, as `TIME_FROM_SERIAL` and `TOTIME` can make such times.
If your claim is about ordinary times only, say so in it: `TIME_SECOND t LESS THAN 60 AND TIME_SERIAL t AT LEAST 0 AND TIME_SERIAL t LESS THAN 1 IMPLIES ...`.
A claim that is FALSE only of a leap second such as 12:30:60 is `unknown`, because L4 has no way to write that time in a counterexample.
The report says so, and `TIME_SECOND t LESS THAN 60 IMPLIES ...` is enough to add.
Do not rely on a proof about a `DATETIME` made of a `TIME` of 108 days or more, or about a `TIME` whose hour has more than 18 digits: for those `l4 run` itself gives a wrong answer today ([#1738](https://github.com/legalese/l4-ide/issues/1738), [#1658](https://github.com/legalese/l4-ide/issues/1658)).

Like `l4 run`, it looks only at the parts of a record that the claim reads.
A field that no rule reads is left out of the question, and named at the end of the report.

Some things no solver can work out: a square root, the length of a text, joined text, text read as a date (`DATEVALUE`), and what `FETCH`, `POST` or an obligation gives.
A claim that does not depend on one of these is still proved.
One that does is `unknown`, and the line says which and where:

```
  unknown   9:1   #ASSERT x AT LEAST 0 IMPLIES SQRT x AT LEAST 0
                  whether it holds depends on what no solver can work out
                  - no solver can work out `SQRT` in `the assertion`  9:30
                    pass its value in as an input (a GIVEN or an ASSUME), and it is only one more value to try
                  the evaluator tried 9 points, and it holds at each
```

The advice is to move the value out of the rule: let the rule take the length of a name as an input, for example, and not work it out.

A claim whose rules read a setting of the computer it runs on, with `ENV`, may have another answer on another computer.
Where the evaluator gave the answer, its line says so and names the setting; a proof holds whatever the setting is.

## Dates

`l4 prove` reasons about dates as L4 has them: days of the Gregorian calendar, in any year, before year 1 as well as after.
A date it chooses is always a real one.

So an assertion that is false only before the year 1 is refuted:

```l4
§ `Years`
    GIVEN d IS A DATE

#ASSERT DATE_YEAR d AT LEAST 1
```

```
  refuted   4:1   #ASSERT DATE_YEAR d AT LEAST 1
                  counterexample: d = 29 February 0
                  the evaluator found this one: the assertion is FALSE there
```

To compare two dates (`AT LEAST`, `GREATER THAN`, and so on) the file needs `IMPORT daydate`, as it does for `l4 run`.
The date rules of `daydate`, such as `` `add months` ``, `` `add years` ``, `` `the later of` ``, `Date`, `YMD`, a date plus some days and the days between two dates, are read as the library writes them.
A claim about them is checked for every date and not only for a few:

```l4
IMPORT daydate

§ `A deadline`
    GIVEN start IS A DATE
          days  IS A NUMBER

-- the days between a date and the date some days later
#ASSERT ISINTEGER days IMPLIES (start PLUS days) MINUS start EQUALS days

-- six months on is later
#ASSERT `add months` start 6 GREATER THAN start
```

Both come back `proved`.

A day that a month does not have deserves a look.
One month after 31 January would be 31 February, and `` `add months` `` takes the last day of February.
If a claim holds only because of that, the report says so, and shows a date where the other choice would break it:

```l4
IMPORT daydate

§ `A notice period`
    GIVEN start IS A DATE

#ASSERT DATE_MONTH start EQUALS 1 IMPLIES DATE_MONTH (`add months` start 1) EQUALS 2
```

```
  proved    6:1   #ASSERT DATE_MONTH start EQUALS 1 IMPLIES DATE_MONTH (`add months` start 1) EQUALS 2
                  it holds because a day that a month does not have, such as 31 February, counts as the last day of the month; if it counted as the first day of the next month, it would be FALSE at start = 29 January 2001
```

Check which of the two the law intends.

`DATE_FROM_DMY` makes a date only from a day, month and year that make one.
Anything else raises an error, and a value at which it raises counts against the assertion: `DATE_YEAR (DATE_FROM_DMY 1 1 y) EQUALS y` is refuted at `y = 0.5`, and `ISINTEGER y IMPLIES` it is proved.
`Date` does something else: it rolls a day that is too large into the next month, so `Date 31 4 2023` is 1 May 2023.
`YMD` refuses instead (see [below](#rules-that-refuse)).

## Rules that call themselves, and lists

A rule that calls itself is followed for 20 calls; `--depth` sets another number, up to 1000.
A claim that holds that far is `partial`, and the line shows a value further on:

```l4
§ `Deposits`
    GIVEN months IS A NUMBER

GIVEN m IS A NUMBER
GIVETH A NUMBER
`interest after` m MEANS IF m AT MOST 0 THEN 0 ELSE 5 PLUS `interest after` (m MINUS 1)

#ASSERT ISINTEGER months AND months AT LEAST 0 IMPLIES `interest after` months EQUALS 5 TIMES months
```

```
  partial   8:1   #ASSERT ISINTEGER months AND months AT LEAST 0 IMPLIES `interest after` months EQUALS 5 TIMES...
                  it holds wherever no rule calls itself more than 20 times (raise --depth for more)
                  not covered: months = 21
```

For a list, `l4 prove` first tries to prove the claim for every length: it holds for an empty list, and adding one more item never breaks it.
Where that works, the claim is `proved`, and the line says `for every length`.
A type that is built from smaller values of itself, such as a tree, is treated the same way.

## Rules that refuse

A [`REFUSE`](../../reference/control-flow/REFUSE.md) is a rule's own answer: this case is not one the rule decides.
A claim that holds wherever the rules answer, and not where they refuse, is `partial`, and the line says at which value and in which words they refuse.
Add a condition that keeps the claim away from the refusal, and it is proved or refuted like any other.

```l4
§ `A fee that the rules refuse to work out`
    GIVEN months IS A NUMBER

GIVEN m IS A NUMBER
GIVETH A NUMBER
`late fee` m MEANS
  IF m AT MOST 12
  THEN m TIMES 10
  ELSE REFUSE "the schedule stops at twelve months"

#ASSERT `late fee` months AT MOST 120
#ASSERT months AT MOST 12 IMPLIES `late fee` months AT MOST 120
```

```
  partial   11:1  #ASSERT `late fee` months AT MOST 120
                  it holds wherever the rules answer rather than REFUSE
                  not covered: months = 13, where the rules REFUSE: the schedule stops at twelve months
  proved    12:1  #ASSERT months AT MOST 12 IMPLIES `late fee` months AT MOST 120
```

## A worked example: a rebate that pays some people too much

New Zealand's rates rebate gives a ratepayer on a low income some of their council rates back.
A 2019 conference deck, "Multilateral Isomorphism in L4", encodes it in L4 and prints the rule in words.
The deck's rendering, with its spacing tidied, is:

> so much of the rates payable for that rating year in respect of the property as represents two-thirds of the amount by which those rates exceed 160.00 reduced by $1 for each $8 by which the ratepayer's income for the preceding tax year exceeded 25180.00, that last-mentioned amount being increased by 500.00 in respect of each person who was a dependant of the ratepayer; or 630.00, whichever amount is smaller

The rule is section 3(1) of the Rates Rebate Act 1973.
It was checked on 2026-12-23 against the text of the Act as at 1 July 2026 (`subjects/nz/rates-rebate-act-1973` in `legalese/commons`): two-thirds of the amount by which the rates exceed $160, reduced by $1 for each $8 by which the income exceeds a threshold that grows by $500 for each dependant, "whichever amount is smaller" than a maximum, and never more than the rates.
The Act does not say that a rebate cannot be below 0, so the outer `max 0` of the example is the deck's charts' reading and not the Act's.
The numbers are the deck's, of 2019, and are not today's: the Act as at 1 July 2026 has a threshold of $33,210 ($46,400 for a SuperGold Card cardholder) and a maximum of $830, and an Order in Council can change them.
The example leaves out the rest of the Act (who is a dependant, what counts as income), so a rebate it computes is not what a council would pay.

The deck starts from code that had a bug, which it found by charting the rule's output.
You can see the bug in one clause of the wording: "reduced by $1 for each $8 by which the ratepayer's income ... _exceeded_ 25180.00".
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

Write the wording down instead as a claim about _any_ ratepayer.
The whole file is [rates-rebate.prove.l4](rates-rebate.prove.l4); its end reads:

```l4
§ `Any ratepayer`
    GIVEN rates      IS A NUMBER
          income     IS A NUMBER
          later      IS A NUMBER
          dependants IS A NUMBER

`a ratepayer` MEANS
      rates AT LEAST 0
  AND income AT LEAST 0
  AND dependants AT LEAST 0
  AND ISINTEGER dependants

-- The rule's own words: two-thirds of the amount over 160, "reduced by" the
-- income excess, so a reduction cannot lift the rebate above two-thirds.
#ASSERT `a ratepayer` IMPLIES `rebate` rates income dependants AT MOST (2 TIMES `rates excess` rates) DIVIDED BY 3

-- The claim most people write first: the rebate never rises when income rises.
#ASSERT `a ratepayer` AND later AT LEAST income IMPLIES `rebate` rates later dependants AT MOST `rebate` rates income dependants
```

The condition `` `a ratepayer` `` matters.
Without it, the first counterexample found would have half a dependant.

Then `l4 prove rates-rebate.prove.l4` answers:

```
  refuted   51:1  #ASSERT `a ratepayer` IMPLIES `rebate` rates income dependants AT MOST (2 TIMES `rates excess...
                  counterexample: rates = 8, income = 8, dependants = 8
                  the evaluator found this one: the assertion is FALSE there
  proved    54:1  #ASSERT `a ratepayer` AND later AT LEAST income IMPLIES `rebate` rates later dependants AT MO...

  2 #ASSERTs: 1 proved, 1 refuted
  solver: Z3 version 4.16.0
```

Read the counterexample as a case to try.
Rates of $8 are below the $160, so the words allow no rebate at all.
The income of $8 is far below the threshold, so the income excess comes out negative, and the rule pays $8: the whole of the rates.

The second claim is `proved`, and it is true of the buggy rule, so it could not have found this bug.
A larger income never makes the income excess smaller, so the rebate never rises with it.
The buggy rule's mistake is that the excess can be negative, which makes the rebate too _large_ for a low income, not that the rebate moves the wrong way.
The claim that found the bug is the one that restates the rule's own words: assert the sentence of the rule, not an intuition about how its outcome should behave.

The fixed rule does not let the excess go below zero before it divides:

```l4
`income excess` income dependants MEANS
  FLOOR ((max 0 (income MINUS `allowable income` dependants)) DIVIDED BY 8)
```

With that one change both claims are `proved`.
With the Act's threshold and maximum of 1 July 2026 in place of the deck's, each rule gets the same verdicts.

## Asking about every rule: `--all`

`--all` looks at every rule that has an input, with or without an `#ASSERT`.
It asks whether the rule gives an answer for every input, whether it refuses anywhere, and, for a yes-or-no rule, whether it is ever TRUE and ever FALSE.

```
  refuted   3:1   `share` answers for every input
                  counterexample: k = 0
                  the evaluator found this one: the rule raises there: Division by zero in the operation: DIVIDED BY
  refuted   9:1   `fare` answers for every input
                  counterexample: k = Senior
                  the evaluator found this one: the rule raises there: The value Senior reached a CONSIDER that has no branch for it. Add a WHEN branch for this case, or a catch-all OTHERWISE branch. If the CONSIDER has a warning, it lists the branches still needed.
```

Here `share` divides 100 by its input, and `fare` has a case for `Adult` and for `Child` but none for `Senior`.
On the fares above it finds that `` `gets the concession` `` is never TRUE.
A refusal counts as an answer, and the line says where it is.
It takes longer than proving your own assertions.

## Exit status

| status | meaning                                                                                                                                   |
| ------ | ----------------------------------------------------------------------------------------------------------------------------------------- |
| 0      | nothing was refuted, unknown, partial or in defect, and every assertion with no input came out TRUE or was refused                        |
| 1      | the file, an option or a solver could not be used, part of the file has an error (the rest is still reported), or a limit stopped the run |
| 2      | a claim is `refuted`, or an assertion with no input `fails` or ends in an `error`                                                         |
| 3      | a claim is `unknown` or `partial`, and none of the above                                                                                  |
| 4      | a `DEFECT`                                                                                                                                |

A proof that says nothing still counts as a proof, so it exits 0.

The options, such as `--timeout` (seconds for each solver, and for each calculation, on each claim; 10 unless you say) and `--depth`, are listed with [the command](../../tutorials/getting-started/l4-cli/prove.md).
If a claim runs out of time, give it longer with `--timeout 60`, or install cvc5.

## Machine-readable output: `--json`

`l4 prove FILE --json` prints one JSON document, and the exit status is the same as without it.
A run that cannot start, because the file cannot be read as L4 or no solver is found, prints no JSON.

The document has these keys:

| key                        | value                                                                                                                                                 |
| -------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| `file`                     | the file as named on the command line                                                                                                                 |
| `ok`                       | `true` when the exit status is 0                                                                                                                      |
| `assertions`               | one entry for each assertion, in the order of the file                                                                                                |
| `rules`                    | with `--all` only: one entry for each rule asked about                                                                                                |
| `summary`                  | how many entries have each verdict: `proved`, `partial`, `refuted`, `unknown`, `defect`, `holds`, `fails`, `error`, `refused`                         |
| `solvers`                  | the solvers used: `role` (`first` or `second`) and `version`; also `note` for an old z3, and `asked` for the number of questions the second was given |
| `leftOut`                  | the parts left out because of an error: `name`, `line`, `why`                                                                                         |
| `depth`                    | how many calls of a rule to itself were followed                                                                                                      |
| `refusedAssertionsSkipped` | how many `#ASSERT REFUSED` lines were not attempted                                                                                                   |
| `ignoredFields`            | fields of the inputs that no rule reads: `field`, `type`                                                                                              |

An entry of `assertions` or `rules` has some of these keys.
A key that does not apply is left out, or is `null`.

| key                   | value                                                                                                                                                                 |
| --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `range`, `line`       | where it is: file, line and column, and the line on its own                                                                                                           |
| `verdict`             | the word in the tables above, in lower case                                                                                                                           |
| `assertion`           | the assertion, on one line (in `assertions`)                                                                                                                          |
| `rule`, `claim`       | the rule's name, and what is claimed of it (in `rules`)                                                                                                               |
| `always`              | in `rules`: `true` if the rule is never FALSE, `false` if it is never TRUE                                                                                            |
| `answeredBy`          | the solver that answered; `null` when none did, which includes a counterexample that the evaluator found first                                                        |
| `noAnswerFrom`        | the solvers that gave no answer: `solver`, `reason`                                                                                                                   |
| `detail`              | what the text report says under the line                                                                                                                              |
| `counterexample`      | for `refuted`: each input's name, and its value as text                                                                                                               |
| `samplePointsChecked` | for `proved` and `partial`: at how many values the evaluator said TRUE                                                                                                |
| `holds`, `notCovered` | for `partial`: the limits within which it holds, and a value past them                                                                                                |
| `reasons`             | for `unknown`: `what` stands in the way, its `line`, and the `advice`                                                                                                 |
| `pointsTried`         | for `unknown`: how many values the evaluator tried without finding it false                                                                                           |
| `saysNothing`         | for `proved`: why it says nothing ("its condition is never TRUE, so it says nothing about the rules", or "it holds whatever the rules say, so it does not test them") |
| `refuses`             | for `proved`: where a rule refuses                                                                                                                                    |
| `missingDay`          | for `proved`: how it rests on a day that a month does not have                                                                                                        |

**A script should read `saysNothing` beside the verdict.**
A claim that says nothing is `proved`, and the exit status is 0.
This is its entry, broken over lines here:

```
{"answeredBy":"z3",
 "assertion":"(income GREATER THAN 10 AND income LESS THAN 5) IMPLIES fee EQUALS 99",
 "detail":"its condition is never TRUE, so it says nothing about the rules",
 "line":14,"noAnswerFrom":[],"range":"hollow.l4:14:1-78","samplePointsChecked":64,
 "saysNothing":"its condition is never TRUE, so it says nothing about the rules",
 "verdict":"proved"}
```

The keys come in alphabetical order; read them by name, not by position.
A value that is a date is written in words, as `"29 February 0"`, and any other value as L4 writes it, as `"-0.5"`.

## Seeing what was sent to the solver

`l4 prove FILE --emit-smt FOLDER` writes the questions it would ask a solver to files in that folder, and asks none.
Each is named after your file and the assertion's line and column, as `refunds-8-1.smt2`.
A claim with a condition also gets a file ending `-premises.smt2`, which asks whether the condition can ever be TRUE.
A claim whose answer can depend on `--depth`, or on a rule that refuses, also gets one ending `-within.smt2`.
The files are in SMT-LIB, the common text format of solvers, so another solver can be asked the same question.
Names from your file start `l4_` in them, as in `l4_price`.

## Limits

- It proves what you assert, and with `--all` what is listed [above](#asking-about-every-rule---all).
- It does not attempt the assertions of imported files, or `#ASSERT REFUSED` lines.
- A counterexample that needs an irrational number, as for `x TIMES x EQUALS 2`, cannot be written as an L4 value, so the claim is `unknown`.
- Multiplying two unknowns together is harder for any solver, and a claim that does it may be `unknown`.
- The check of a proof at sample values is a check, not a proof.
- A proof is about your rules as they are written.
  Whether they say what the law says is still yours to judge.
