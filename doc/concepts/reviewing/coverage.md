# Which combinations a rule has been tried on: `l4 coverage`

A rule that depends on several yes-or-no conditions can be in many situations.
A filing might be required unless the body is licensed, or dormant, or publicly funded.
That is three conditions, and a fourth if the rule also asks what kind of body it is, so there are sixteen combinations of yes and no.
A test checks the combination its author thought of.
`l4 coverage` lists **all** the combinations, and for each one shows an input that produces it and the answer L4 gives there.
It also shows the combinations that cannot happen, so that nobody wonders whether they were forgotten.

## What a coverage table is for

Three questions, in the order a reviewer usually asks them:

- **Has every combination of the rule's conditions been tried at all?**
  A combination nobody tried is a place where the rule might answer something nobody has looked at.
- **Which combinations can never happen?**
  Two conditions such as "income above 100 000" and "income above 50 000" are not independent: the first without the second is impossible.
  A table that lists impossible combinations as impossible, and says a solver proved it, lets you see that the rule's author and the rule agree about what can happen.
- **What does the rule answer in each?**
  Reading down the answers is a quick way to see whether the rule does what its words say, for example that every exception really does turn the answer around.

A coverage table does not say the rule is right.
It says which cases have an answer in front of you, which is the first step of checking.

## Running it

```
l4 coverage FILE.l4
```

Every rule in the file that branches on a condition gets a table.
(A rule with nothing to branch on, such as `x TIMES 2`, has nothing to cover; the closing line counts them.)

This is the report for `or-leaves.l4`, a file in L4's own examples: a filing is required of every kind of body except the residual one, unless the body is licensed, dormant or publicly funded.
The rule, as written in the file:

```l4
DECIDE `filing is required` IF
      NOT (category EQUALS Other)
  UNLESS `holds a licence`
      OR `is dormant`
      OR `is publicly funded`
```

and the start of what `l4 coverage` prints, with most of the rows left out:

```
l4 coverage: examples/catala/or-leaves.l4

Decision `filing is required`  (or-leaves.l4:14:1-23:30)
  Inputs: category, holds a licence, is dormant, is publicly funded
  Cover points (4):
    c0  category EQUALS Other  or-leaves.l4:20:7-21:9
    c1  `holds a licence`      or-leaves.l4:21:10-22:9
    c2  `is dormant`           or-leaves.l4:22:10-23:9
    c3  `is publicly funded`   or-leaves.l4:23:10-30

  Buckets (16 combinations: 16 witnessed, 0 proved impossible, none undecided):
    c0 c1 c2 c3   status
    F  F  F  F    witnessed by 8 inputs; L4 answers TRUE
          category = Individual, holds a licence = FALSE, is dormant = FALSE, is publicly funded = FALSE gives TRUE
    F  F  F  T    witnessed by 8 inputs; L4 answers FALSE
          category = Individual, holds a licence = FALSE, is dormant = FALSE, is publicly funded = TRUE gives FALSE
    ...
    T  T  T  T    witnessed by 1 input; L4 answers FALSE
          category = Other, holds a licence = TRUE, is dormant = TRUE, is publicly funded = TRUE gives FALSE

Coverage: 1 decision covered (4 cover points, 16 buckets); 16 witnessed by 72 inputs, at most 8 per bucket; 0 proved impossible; nothing undecided; every decision at leaf level; nothing skipped; a call to another rule is one cover point, and conditions inside an arm's result are not cover points.
```

### Reading it

- A **cover point** is one separate yes-or-no condition in the rule.
  `holds a licence OR is dormant OR is publicly funded` is three of them, not one, so each can be seen to matter on its own.
  A condition used in two places in the rule counts once.
  The line after each says where it is in the file.
- A **bucket** is one combination: a row of `T` (the condition holds) and `F` (it does not), one column per cover point.
  Four cover points give sixteen buckets.
- **witnessed** means L4 found a real input that makes exactly this combination true, ran the rule on it, and wrote down the answer.
  The row shows the first such input, and how many there were (at most eight per bucket).
- **proved impossible** means no input at all makes this combination true, and a solver, a program that decides such questions, proved it.
  See below.
- **UNDECIDED** means neither: L4 did not find an input and could not prove there is none, and says why (there is no solver installed, the solver ran out of time, and so on).
  A bucket is also undecided when the rule raises an error at one of the inputs found for it, such as a division by zero or a day that is not a date; the reason then quotes the error and shows the input (from `examples/coverage-report/dates.l4`, which counts the days from 1 March to a date it builds from a day, a month and a year):

  ```
      T    UNDECIDED: L4 raises an error at d = 0, m = 3, y = 0: "DATE_FROM_DMY produced an invalid date from day=0, month=3, year=0"
  ```

  Only an error that a rule's author can cause is named as one that L4 raises.
  An internal error of the evaluator, such as the refusal of a `FETCH` in the safe mode that `l4 coverage` runs in, is not named, except a day, month or year given to `DATE_FROM_DMY` that is not a whole number, and the row of one that is not named says `L4 produced no Catala-renderable value at a witness`.
  An hour given to `TIME_FROM_HMS` that is not a whole number is an internal error that is not named, and its row says `L4 produced no Catala-renderable value at a witness`, which is a limit: the status, undecided, is right, and naming it would print `Internal error ... report this as a bug` for a fault of the rule's author.
  A rule that calls itself without end at such an input stops at one of L4's limits, and which one decides what the report says.
  With the step bound on, which is the default, it stops at `--max-steps` first, whether it adds to the answer of its own call or its answer is the answer of its own call: the answer at that input is left out of its bucket, and the report says so (see the bound, below).
  With `--max-steps none`, one that adds to the answer of its own call, such as one that sums the numbers from its input down to zero, called with a number below zero, stops at L4's limit on depth, and that counts as an error: `L4 raises an error at n = -1: "Stack overflow: …"`.
  With `--max-steps none`, one whose answer is the answer of its own call, such as one that counts down to zero, called the same way, did not stop in 9 minutes (measured 2026-12-22), and a limit that you set stops it, `--eval-timeout` or `--max-eval-memory-mb`.
  A stop at a limit says nothing about the rule's answer there, so the rule is not covered at all: `NOT COVERED: the evaluator stopped at a limit at an input it tried: …`, and the exit status is 1.
  An undecided bucket is never counted as covered.

### A combination that cannot happen

For `bands.l4`, a rate table in which one condition is "income above 100 000" and another is "income above 50 000":

```
  Buckets (4 combinations: 3 witnessed, 1 proved impossible, none undecided):
    c0 c1   status
    F  F    witnessed by 6 inputs; L4 answers 0.1
          f = Filer OF 0, TRUE gives 0.1
    F  T    witnessed by 6 inputs; L4 answers 0.25
          f = Filer OF 50001, TRUE gives 0.25
    T  F    proved impossible: no input makes these conditions hold together
    T  T    witnessed by 2 inputs; L4 answers 0.4
          f = Filer OF 100001, TRUE gives 0.4
```

Income above 100 000 without being above 50 000 cannot happen, so the row `T F` is not a gap in the testing.
It is the solver's word that it cannot happen, and **nothing else checks it**: if you doubt the claim, read the two conditions and ask yourself.
A table with 502 impossible rows out of 512, as `many-bands.l4` has, prints the first sixteen and says how many more there are; `--all` lists them all.

### When the answers inside one bucket differ

Sometimes one bucket has several inputs, and the rule gives different answers at them, because the answer depends on something the conditions do not decide.
The row then says so, instead of printing one answer as if it covered the bucket:

```
    F    witnessed by 3 inputs; L4's answer DIFFERS across them: 3 different values (0, 50, 49.95)
          income = 0 gives 0
          income = 1000 gives 50
          income = 999 gives 49.95
```

(From `examples/coverage-report/varies.l4`, whose allowance is a tenth of the income above 1000 and a twentieth of it otherwise: every income that is not above 1000 lands in one bucket.)

### Inputs that no condition reads

L4 tries every input at a few values, the same values for every input of the same kind:

- a number at zero, at each number the conditions mention (the rules they call count too), and at one either side of each, so at zero alone when they mention no number;
- a true-or-false input at both;
- a choice at every option, with the fields of an option or a record at the values of their own kinds, two levels deep;
- a date at the dates listed under "Dates", below.

It tries every combination of those values, up to 4,096 of them (past that, 4,096 spread across them), and keeps the first eight that land in each bucket, in an order in which the first input changes fastest.
A bucket that none of them lands in gets its input from the solver, if one is installed, and its row says so.

If any input is of a kind that has no value within those two levels, such as a record whose field is a record whose field is a record with fields of its own, there are no combinations at all: no input is tried, not even a true-or-false one, and every bucket gets its input from the solver, or is `UNDECIDED` when there is none.

An input that **no condition reads** is tried at those values too, but no bucket depends on it, so the values it has in a bucket are only those that came with the first eight inputs.
The report names such inputs under the heading of the decision:

```
  Inputs no condition reads (tried at the same values as the other inputs, so the answers below may vary with them): income
```

The answers shown for that decision are then answers at those values only, and the rule may answer differently at others.
(From `examples/coverage-report/unread.l4`, whose only condition is a true-or-false input: it mentions no number, so `income` is tried at zero alone.)

## The exit status

A script can tell a complete run from an incomplete one by the exit status:

| status | meaning                                                                                                                                                                                                                              |
| ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 0      | every rule is covered, and every bucket is witnessed or proved impossible                                                                                                                                                            |
| 1      | the file did not check, `--decision` names a rule the file does not have, `Z3_MEMORY_MB` is not a whole number of megabytes from 1 to 1048576, or `--eval-timeout` or `--max-eval-memory-mb` stopped the run, whatever else it found |
| 2      | at least one bucket is undecided                                                                                                                                                                                                     |
| 3      | none is undecided, but some rule is covered only by its conditions as written (below), or not at all, or nothing was covered                                                                                                         |

A run that covered nothing exits 3, not 0, so that a file with no conditions is not read as a clean bill.

## Options

| option              | effect                                                                                                                                                                                                                                                                                                |
| ------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `--decision NAME`   | cover only this rule; repeat for several. Without it, every rule of the file that branches on a condition                                                                                                                                                                                             |
| `--all`             | list every input of every bucket, and every bucket proved impossible                                                                                                                                                                                                                                  |
| `--json`            | write the report as JSON on standard output; the closing coverage line goes to standard error                                                                                                                                                                                                         |
| `--timeout SECONDS` | give the solver this long for each question (a bucket can need several); past it the bucket is undecided (default 10)                                                                                                                                                                                 |
| `--max-steps N`     | do not try a candidate that goes over N steps on its own (candidates are evaluated at most 16 at a time with N for all of them); a search of a decision stops after 8 evaluations over N, and a witness whose answer goes over N is left out of its bucket (default 100000; `none` removes the limit) |

The solver is [z3](https://github.com/Z3Prover/z3), found through `Z3_EXE` if you set it, then in the folder that holds `l4` (following a link to `l4`), and otherwise on your `PATH`.
It has 2048 MB of memory, or as many megabytes as `Z3_MEMORY_MB` says.
Without it, a bucket that none of the tried inputs produces is `UNDECIDED`, and the run exits 2; every other bucket is reported as usual.

## Limits

These are stated here, and printed in `l4 coverage --help`, because you would otherwise find them out from a wrong conclusion.

- **What a cover point is.**
  The separate conditions in the conditions a rule branches on: an `UNLESS` chain, a `BRANCH` or `IF`, each `WHEN` of a `CONSIDER`, or the body of a rule that returns true or false.
  `a OR b` is two; a condition used twice is one.
  A call to another rule is **one** cover point: the conditions in its body are not cover points, though its numbers are among the values each input is tried at (see [Inputs that no condition reads](#inputs-that-no-condition-reads)).
  A condition inside the _result_ of one arm is not a cover point.
- **A `CONSIDER`** in a rule that does not return true or false has one cover point for each `WHEN`: `CONSIDER p WHEN basic` is the condition `p EQUALS basic`, as the same rule written with `BRANCH` and `IF` has it.
  That holds when every `WHEN` names a number, an option that has no fields, or `EXACTLY` a value, and any `OTHERWISE` comes last.
  A `WHEN` that takes an option's fields apart (`WHEN many n`), puts a pattern inside a pattern (`WHEN JUST basic`), or gives a new name to whatever reaches it is not one yes-or-no condition, and neither is a `WHEN` after an `OTHERWISE`, which is never reached.
  A rule with one of those is not covered: the report names it, says which arm stopped it, and the exit status is 3.
  A `CONSIDER` with no `OTHERWISE` whose `WHEN`s miss an option leaves `UNDECIDED` the bucket in which none of them holds, since the rule raises an error at that option, and marking the rule `@nonexhaustive` does not change this.
  In a rule that returns true or false, a `CONSIDER` whose `WHEN`s all name numbers and which ends in an `OTHERWISE` has one cover point for each `WHEN`, each shown with the place of the whole `CONSIDER`; any other `CONSIDER` there is one condition, which the ladder diagram breaks into its parts.
- **Text and other values the solver cannot read.**
  To find inputs and to prove combinations impossible, L4 first writes a rule's inputs and conditions in the language of the solver, and that language has no text, no lists, no `MAYBE` and no other type that takes a parameter (it has dates: see "Dates", below).
  So a rule is not covered when one of its inputs is text, a list, a `MAYBE` or of another type that takes a parameter, whether or not a condition reads it, or when a condition works on any of those: the report says `NOT COVERED`, with a reason that starts `out of fragment`, and the exit status is 3.
  That includes a `CONSIDER` over text, such as `CONSIDER colour WHEN "red" THEN …`, and one with a `WHEN NOTHING`, such as `CONSIDER m WHEN NOTHING THEN …`.
- **How many.**
  With _n_ cover points there are 2ⁿ buckets, and past twelve cover points the rule is covered by its conditions as written instead: the report says `AT RUNG LEVEL` and why, and the exit status is 3.
  It does the same where, at one of the candidate inputs at which every rung has a value, a condition raises an error where an earlier condition of its own rung already decides it, such as `x EQUALS 0` guarding `10 DIVIDED BY x GREATER THAN 2`: that input would otherwise belong to no bucket.
  A rung is one of the conditions as written that the rule branches on: the whole of an `AND` or `OR` chain, and each arm of a `BRANCH`, except that a rule's condition and its first `UNLESS` clause together with any that follow it are rungs of their own, as is the `d` of `c AND NOT d` where that `AND` is the outermost one (`c` may be an `OR` or an `AND`, if it is in parentheses or on lines of its own: `a OR b AND NOT d` on one line groups as `a OR (b AND NOT d)` and is one rung); `a AND b AND NOT d` written out is one rung, because it is grouped `a AND (b AND NOT d)`.
  The check is made only at the candidate inputs at which every rung has a value: the rungs are evaluated together, so it misses an input that is not a candidate (see below) and a guard in one rung at an input where another rung raises.
- **A later arm that raises where an earlier arm answers.**
  A condition that raises an error at an input leaves that input out of every bucket.
  Where an earlier arm answers at an input at which a condition raises, the rule is still covered if another input that L4 tries takes the same arm and gives every condition a truth value.
  Two inputs take the same arm when they agree on the conditions L4 reaches, which are the conditions of each arm up to the one that answers, and, in an `UNLESS` chain, those after the first `UNLESS` only where the condition before it holds.
  In `BRANCH IF n AT MOST 0 THEN 0 IF 10 DIVIDED BY n GREATER THAN 2 THEN 1 OTHERWISE 2`, zero is left out, minus one takes the first arm too, and the rule is covered (from `examples/coverage-report/later-arm-covered.l4`).
  A condition that L4 does not reach at an input that is left out is neither compared nor evaluated.
  Where no input that L4 tries agrees with a left-out input on the separate conditions, but one agrees with it on the conditions as written, the rule is covered `AT RUNG LEVEL`, and the exit status is 3.
  Where no input that L4 tries agrees with a left-out input on the separate conditions or as written, the rule is not covered, the report says at which input L4 answers and which condition raises there, and the exit status is 3 (from `examples/coverage-report/later-arm.l4`).
  Only the inputs that L4 tries are compared, the candidates listed under [Inputs that no condition reads](#inputs-that-no-condition-reads).
  A condition that raises at an input that is not a candidate, or at a candidate left out because it went over the step bound, because a count was spent, or because the probe found a value in it heavy, is not seen, so a bucket in which an earlier arm holds can still be wrongly proved impossible, though L4 answers there, which is a known limit (legalese/l4-ide#1126).
  L4's answer at a left-out input is worked out where no input that L4 tries agrees with that left-out input, and where a condition that the comparison needs goes over the step bound.
  Where L4's answer at a left-out input goes over the step bound, it is not known whether L4 answers there, so the rule goes to the rung level, where it is not covered if the rungs fail the same way, and the report says at which input and at which bound the check could not be made (`heavy first arm` in `examples/coverage-report/later-arm-over-bound.l4`, which is not covered, under `--max-steps 300`).
  Where a condition that the comparison needs goes over the step bound at a left-out input, the rule loses its leaf level if L4 answers there or its answer goes over the bound too, and the input is passed over if L4 gives no answer there.
  A condition of a rung that L4 reaches can be one that L4 itself skips at the input, such as a later condition of an `OR` whose first condition holds, and it is compared all the same, evaluated alone, so it can go over the step bound where L4 never evaluates it.
  A rule whose compared condition goes over the step bound on its own at a left-out input loses its leaf level, and the report says that the condition takes more than the bound to evaluate on its own, which is a limit of the check (`a condition that L4 skips` in `examples/coverage-report/later-arm-compared.l4`, under `--max-steps 5000`).
  An evaluation of the check of a later arm that raises (L4's answer at a left-out input, a rung, a condition that the comparison needs) that takes more than 1000 steps is counted, whatever it gives, and after 8 of them in one search the check stops, and the rule goes to the rung level.
  An evaluation of the check that takes 1000 steps or fewer is not counted, and a bound of 1000 steps or less has no count.
  With `--max-steps none` the check of a later arm that raises has no bound and no count.
  `l4 export catala` has no `--max-steps`, and gives the check of a later arm that raises a bound of its own, 100000 steps, with a first try under 1000 steps and a count of 8, and a rule for which the check cannot be made gets a witness gate at rung level or none.
  An input at which the rule itself raises has no answer to lose.
- **Witnessed** means the input realises the bucket and the evaluator agrees.
  The inputs come from a fixed set of candidates, the values listed above under "Inputs that no condition reads" and, for a date, the dates below, at most eight per bucket, so the witnesses among the candidates do not depend on which solver is installed; the proved impossible claims and the witnesses the solver finds do.
  An input outside that set is not tried, except for a combination that no candidate realises, which the solver is asked for: an input it finds is replayed through the evaluator before it is reported, and is marked as found by the solver.
  When one input's kind has no value two levels deep, there are no candidates, and every witness is the solver's; see above.
- **Dates.**
  A date is read as a day, a month and a year, and the solver chooses only dates of the Gregorian calendar, in any year, as the evaluator reads one: year 0 and the years before it are dates.
  A date input is tried at 29 February 2000 and 1 January of year 0, then at the dates the rule writes as `DATE_FROM_DMY` of three whole numbers that make a date and the day before and the day after each of them, then at a fixed list about leap days, the ends of months and years, 1900 and 2000, and year 0 and the years before it.
  Where the rule writes no date that is 19 dates in all, so three date inputs have 6,859 combinations of candidates, and a rule is tried at 4,096 combinations at most.
  What is read is a date as an input, as a field of a record and in an option of a choice; `DATE_FROM_DMY`, `DATE_DAY`, `DATE_MONTH` and `DATE_YEAR`; and the order and the equality of two dates.
  A day number is read too: `DATE_SERIAL` and `DATE_FROM_SERIAL` wherever they stand, the library's `Date`, a date some days after another and the days between two dates.
  A day number is read as `l4 prove` reads it, so the solver is held to the calendar: a date that it chooses is a real one, and the day number of a date and the date of a day number agree with the evaluator's.
  A number that the solver chooses is shown as a number, and a date as `DATE_FROM_DMY`.
  The library's `Date` rolls a day or a month outside the month on, as `l4 run` does: `Date 31 2 2023` is 3 March 2023, and a month below 1 rolls back into the year before (month 0 is December of the year before).
  The library's `YMD` is not read, because it has a `REFUSE` for a month or a day that does not exist, and a rule with a condition that reaches a `REFUSE` is not covered: the report says `out of fragment: this kind of expression`.
  The clock (`TODAY`), text read as a date, and the sorts `TIME` and `DATETIME` are not read either, and other forms that read time are refused by name as well, for example `RULES EFFECTIVE DATE` and `EVER BETWEEN`.
  A rule that reaches one of these is not covered, and the report names it, for example ``NOT COVERED: out of fragment: a call to `TODAY`.``
  Reading a day number makes some combinations slow for the solver, for example the month of the day after a 29th of February, in any year.
  A combination that the solver does not decide within `--timeout` is reported undecided, with that reason, and is never counted as covered.
  A month that the solver chooses beyond about 500,000 is where the evaluator stops counting the months of the library's `Date`, at its recursion depth.
  That figure was measured, with the year 2020, as a value at `Date 1 498750 2020` and a stack overflow at `Date 1 499999 2020`, and it is not exact.
  At the default `--max-steps` a witness that far goes over the step bound first, and the combination is reported undecided, with the step limit and `--max-steps` named.
  With `--max-steps none` it is the depth stop, which the report calls "an encoding defect", and which here names the evaluator's limit.
  `--timeout` bounds the solver and not the evaluator, which replays the candidates, and the evaluator has its own bound, the number of steps that one evaluation may take.
  The library's `Date` counts the months by a rule that calls itself, about 2 steps for each month (measured: `Date 1 1000 2020` takes 2084 steps, and `Date 1 10000 2020` takes 20834), so a candidate whose month is a large number takes steps in proportion, and every number that the decision mentions is a candidate for that month.
  `l4 coverage` does not try a candidate that goes over `--max-steps` steps on its own, 100000 unless the flag says otherwise (a month of about 48,000 in the library's `Date`; `none` removes the limit).
  It evaluates candidates at most 16 at a time with the bound for all of them together, and one by one, each with the bound, where that is not enough, so that a candidate that goes over the bound on its own is never tried inside a batch (decided by Claude 2026-12-22, pending Meng's review).
  Before it evaluates the candidates, it tries each value of each input once, with every other input at its first value, where a decision has more than one input; a value that goes over the bound is not tried with any value of the other inputs, so a month that is too large costs one evaluation and not one for every year and amount beside it.
  That look for heavy values has a count of its own: after 16 evaluations that went over the bound (the evaluation at the first values, and each value found heavy) it looks at no more values.
  The values it had not looked at are not tried and are counted with the candidates not tried, never as impossible, and the values it had found light are tried, by a search whose count of 8, below, the look did not use (decided by Claude 2026-12-22, pending Meng's review; 12, 16 and 24 all try the light candidates of a decision with nine heavy values of one input, and 8 does not).
  A candidate that is not tried is no witness, and the report counts it: a line in the decision, a clause in the coverage line, and `candidatesNotTried` in the JSON, only where the count is above 0.
  At the leaf level, where a candidate was not tried and a condition after the first of a rung may raise, the decision is read at rung level, and the reason says that the check that no condition raises where an earlier one decides it could not be made at the candidates that were left out (decided by Claude 2026-12-22, pending Meng's review; assumed, not ruled).
  A condition may raise unless it is built only of literals, the decision's inputs, AND, OR, NOT, comparisons, PLUS, MINUS and TIMES, and DIVIDED BY a numeric literal other than 0; a call (a date comparison is one: it is a call of the library's order), a field access, a date function and MODULO may.
  MODULO is not on the list even by a literal, because `x MODULO 1` raises at a fractional `x`, and a division by a sum of literals, `x DIVIDED BY (1 PLUS 1)`, is not a literal, so it may raise too (decided by Claude 2026-12-22, pending Meng's review).
  So a decision whose later condition is a call is read at rung level when candidates were left out, and putting the condition that cannot raise last avoids it; the rule is conservative, and it depends on the order of the conditions.
  A decision whose later conditions cannot raise, such as a first condition followed by a comparison of an input with a number, stays at leaf level, and so does a decision in which no candidate was left out, whatever its conditions.
  A combination that no tried candidate realises goes to the solver, and is never reported impossible because a candidate was not tried: only the solver's own `unsat` does that.
  A solver's witness whose conditions or answer go over the bound is asked for once more, with each number held inside a window about zero, each number of a record input its own, that widens from 16 to four times the sum of the numbers the rule writes, and the new witness is replayed in L4 as the first was (decided by Claude 2026-12-30, pending Meng's review).
  The number is held whether it is an input or in a field of a record input, and a date, and a number more than four records deep, are not held.
  A number that has no window with a witness at any width is left free, and the others are held, in turn.
  The combination is undecided where the second witness goes over the bound too, where the solver says unknown or runs out of time in a window, where the search's count (or the answers' count) was spent before a window was asked for, and where no number has a window with a witness.
  The reason is then that of the first witness: its conditions took more than the bound, with the step limit and `--max-steps` named, or its answer did.
  Where the second witness does not realise the combination the report names an encoding defect, as it does for the first.
  A witness whose answer goes over the bound is left out of its bucket, which is witnessed by the others, and is undecided only where none is left; a witness left out is not counted as a candidate not tried (decided by Claude 2026-12-22, pending Meng's review).
  The row of a witnessed bucket says how many of its witnesses were left out, as `and 6 more inputs whose answer was not worked out (--max-steps)`, and so do the decision and the coverage line, with the total for witnessed buckets (`Inputs left out of witnessed buckets: ...`).
  The witnesses of a combination that is undecided because none of them has an answer are in no count; its row says what became of them, below.
  In the JSON, the top has `candidatesNotTried` (the total, where it is above 0), `stepLimit` (the bound, where `candidatesNotTried` or `witnessesLeftOut` is there) and `witnessesLeftOut` (the total, where it is above 0, over witnessed buckets).
  Each decision has `candidatesNotTried` where it is above 0, `stopBudgetSpent` (true) where the search's count, below, was spent, `probeBudgetSpent` (true) where the probe's count was spent with values it had not looked at, and `witnessesLeftOut` where it is above 0, and each bucket has `witnessesLeftOut` where it is above 0.
  A run that leaves nothing out and spends no count has none of these keys.
  Three counts of evaluations that went over the bound each stop what they count, in one search of a decision: the probe's (16, above), the search's (8) and the answers' (40) (decided by Claude 2026-12-22, pending Meng's review).
  A fourth count, 8, belongs to the check of a later arm that raises (above): it counts the evaluations of that check that take more than 1000 steps, whatever they give, and not the evaluations that went over the bound, and it does not count those of 1000 steps or fewer, so that a decision with thousands of raising candidates pays for each of them (decided by Claude 2026-12-23, pending Meng's review; measured below).
  A search is made at the leaf level and, where the leaf level cannot be used, again at the rung level, each with counts of its own, and the report and the JSON describe the last.
  The search's count, 8, counts a batch of candidates that went over the bound, a candidate on its own that did, and the replay of a solver's witness that did; it does not count the probe's evaluations, the answers, or the replay of a witness that the solver gave again in a window (decided by Claude 2026-12-30, pending Meng's review).
  After 8, the search tries no more candidates and replays no more of the solver's witnesses: the candidates that are left are counted as not tried, the combinations that need a replay are undecided with "not replayed" and the bound named, and none is proved impossible for that (a solver's `unsat` still is).
  A pair of values that the probe cannot see, such as the two inputs of a product, is found one candidate at a time, and the search's count bounds how many are, so that a decision with many such pairs leaves most of its candidates not tried and says so.
  The answers' count, 40, counts the answers at witnesses that went over the bound; the answer at a witness that the solver gave again in a window is the same answer, and is not counted again.
  The answer at the first witness of every bucket is worked out first, with the answer at the solver's witness for each bucket that no candidate realises; then, for a bucket with no answer yet, its next witnesses one by one; then the rest.
  After 40, the witnesses that are left are not worked out, so that a bucket may show fewer witnesses than it has, which its row says, and it is undecided only where none of its witnesses has an answer.
  The row of an undecided combination says which of three cases it is: `L4's answer at every one of its 3 witnesses takes more than 100000 steps to work out (--max-steps)` where every witness went over the bound (`at its only witness` where there was one); `L4's answer at 2 of its 3 witnesses takes more than 100000 steps to work out, and at the other 1 it was not worked out, 40 answers having gone over the bound (--max-steps)` where some went over and the count was spent before the others were reached; and `not worked out: 40 answers of this decision went over the bound (--max-steps)` where it was spent before the first witness was reached.
  The answers' count can be spent by answers that go over the bound before the light witnesses of other combinations are reached, and those combinations are then undecided although a light witness exists: a decision of 128 combinations whose first witnesses are all heavy, measured 2026-12-22 (a load of about 22, 7.3 s, no flag), witnessed 39 and left 89 undecided, 49 of them with `not worked out: 40 answers ...` and 40 with the second reason.
  On a 64-combination decision of the same shape the adversarial round found that the build before #1173 and `--max-steps none` witnessed all 64, so `--max-steps none`, or a bound above the heaviest answer, works every answer out, at the cost that the answers then take.
  The solver is asked at least once for every combination that no tried candidate realises, and `--timeout` bounds each question and not their total, so a decision with many conditions can take minutes in the solver whatever the step bound.
  Measured 2026-12-22: 6 conditions of which the first needs a heavy month and the others are `m MODULO k EQUALS 0` took 19.8 s at a load of 6 to 10, where they took 82.9 s before the stop budget (the adversarial round, load not named), and 8 conditions were killed at 200 s (128 s of CPU, the same load); the solver is asked for each combination that no tried candidate realises, whether or not its witness is replayed, and was left alone (decided by Claude 2026-12-22, pending Meng's review).
  Since MODULO may raise, those decisions are now read at rung level, as one cover point of two combinations, and took, in one run, 13.3 s of CPU (35.7 s of wall time at a load of 99) for 6 conditions and 14.1 s (37.1 s, load 90) for 8, with the solver asked for the one combination that no candidate realises, whose witness goes over the bound, so that it is undecided (exit 2).
  The bound and the first three counts act only on evaluations that go over the bound, and not on what the evaluator takes in all: a decision whose every candidate stays under the bound can still take minutes (measured 2026-12-22 by the adversarial round, load not named for either: 100 s (and over 120 s when it was run again at a load of 6 to 39) with 3 inputs and 3375 candidates that each build one `Date` of at most 2931 months, and 118 s and 1.07 GB with 64 combinations, 27 of them witnessed, whose answers take about 98,000 steps).
  The first three counts themselves allow up to 88 evaluations at the bound in one decision: the probe's 16 and the search's 8 at the leaf level, the same again at the rung level, and the answers' 40.
  The replay of a witness in a window, and its answer, are in none of them, and each window asked for can add one evaluation at the bound.
  The solver is asked at one level only, so there are at most 7 windows after a replay that went over and 39 after an answer that did, and 88 + 7 + 39 = 134 evaluations at the bound in all.
  The fourth adds, at each level, up to 8 evaluations that took more than 1000 steps, and the one that ends the check, and it leaves out the evaluations of 1000 steps or fewer that each raising candidate pays for; the worst case below was measured with neither.
  The evaluations of the check that take 1000 steps or fewer are not counted, so a decision with thousands of raising candidates pays for each of them: the adversarial pass measured, with no flag and the load not named, 62 s against 36 s for the control in `l4 coverage` and 36.4 s against 4.0 s in `l4 export catala`, for 3,784 raising candidates at each of which five conditions of about 975 steps are evaluated.
  Computed and not measured, a raising candidate costs at most about 25,000 steps in the check, and 4,096 candidates about 2.7 minutes at one level.
  Nothing caps the total of the evaluations that stay under the bound, which is legalese/l4-ide#1211, and it is not fixed here (decided by Claude 2026-12-23, pending Meng's review).
  In the library's `Date` an evaluation that stops at the bound takes about 0.9 s, so a decision built to spend every count at both levels is the worst case: it took 65.6 s at a load of 8 (the adversarial round) and 91.6 s at a load of about 30 (measured 2026-12-22, 317 MB, exit 2, 0 witnessed, 12 undecided).
  No flag caps that total; a smaller `--max-steps` makes more values heavy, and `--eval-timeout` bounds one evaluation.
  `--eval-timeout` and `--max-eval-memory-mb` bound each evaluation, not the run; a hit exits 1.
  The search at the rung level, after the leaf level's, costs about as much again as the first: 18.2 s and 33.4 s on two decisions that differ only in their last condition, a comparison of numbers and a call (the adversarial round, load not named), and 36.6 s and 68.5 s of CPU here at a load of 70.
  The reproducer of legalese/l4-ide#1173, a decision with a month, a year and a salary as inputs and 1000000 in the condition on the salary, ran past 120 s and over 2 GB before, and took 13 s with no flag (12.4 s of CPU, measured 2026-12-22 on a host at a load of about 8), with 243 of its 729 candidates not tried.
  `--eval-timeout SECONDS` and `--max-eval-memory-mb MB` are separate, and both are off unless given: they stop the run, and the decision that reaches one, and every decision after it that is evaluated, is `NOT COVERED: the evaluator stopped at a limit at an input it tried`, with the limit named, and the exit status is 1.
  The memory limit counts every byte that an evaluation allocates and not only what it keeps, so it can stop a run that would have finished.
  A date that is built from a number, `DATE_FROM_DMY 1 1 (y PLUS 1)`, raises where `y PLUS 1` is not a whole number, and no combination of conditions that holds only there is witnessed.
  The report takes its conditions from a diagram that reads a call of an operator back as that operator only where the call is of the built-in that the checker chose, and not from the name alone (legalese/l4-ide#1133).
  A definition of the same name is a different function, whether it is a rule of the file, a local definition of a `WHERE` or a `LET`, a function that a lambda binds, or an overload from a library, and a call of it stays a call: the call is one condition, and it is lowered as any call is.
  The names are `__GEQ__`, `__LEQ__`, `__LT__` and `__GT__` for the orders, `__EQUALS__` for the equality, `__PLUS__`, `__MINUS__`, `__TIMES__`, `__DIVIDE__` and `__MODULO__` for the arithmetic, `__AND__`, `__OR__`, `__IMPLIES__` and `__NOT__` for the connectives, and `__CONS__` for lists.
  A call of a rule of the file or of a library is lowered by the rule's body where the types in it are read, so a file's own order of dates, which compares the years alone, is read as that order and not as the calendar's, and the library's order of dates is read as the calendar's; the library's order of times is refused as ``out of fragment: the type `TIME` ``.
  The call is still one cover point, and the body gives it none of its own.
  A call of a local definition that takes parameters is refused by name, as ``out of fragment: the local definition `__GEQ__` takes parameters``, a call of a function that a `LET` or a `WHERE` binds as ``out of fragment: a call to `__GEQ__` ``, a function value that a top-level rule of no parameters gives as ``out of fragment: `__LT__` applied to 2 of its 0 parameters``, and a function-typed parameter as `out of fragment: a function-typed value`.
  The decision is then covered by its conditions as written where those can be read, or not covered where they are refused too.
  This holds whether or not the decision reads a date.
  One case is not refused: the diagram keys a call of a local definition by the body it stands for, so where the same condition is written out earlier in the decision the two are one cover point, and the call is not lowered on its own (observed once, in a decision whose local `__GEQ__` was the equality of two years and whose first leaf was that equality).
  Before the diagram read a call back by identity, a decision that read no date and defined a local of one of these names was read as the built-in, and the report could say that a combination was proved impossible which the rule realises, with exit status 0 (legalese/l4-ide#1133); such a decision is now refused by that name.
  A `NOT`, `AND`, `OR` or `IMPLIES` that the file defines as a local, or binds with a `LET`, is a call, and is refused in the same way, where the built-in one is drawn as the structure of the decision; one that the file defines at the top level is lowered by its body, as any rule of the file is.
  One reading of a name is left: the split of a decision's conjunction with a negated clause into the conditions it branches on (the rungs) still goes by the spelling of `__AND__` and `__NOT__`, so a file's own `__AND__` or `__NOT__` can reach it only in forms that are refused: over dates or records, the split gives conditions that are not truth values and the decision is refused (`a ladder condition that is not BOOLEAN`), as a local of a `WHERE` or a `LET` the body is not split and the call is refused by name, and a call of a top-level `__AND__` or `__NOT__` over truth values is rejected by the checker as ambiguous with the built-in.
  A text that is an operand of an `AND` or an `OR` keeps in a condition the value that the checker gave it (an `OR`'s is FALSE and an `AND`'s TRUE), also where the text is under a `NOT`, an `IMPLIES` or the condition of an `IF`, including inside the argument of a call; the editor's coverage analysis reads its conditions by spelling and does not keep it.
- **Proved impossible** is the solver's claim alone, and nothing else checks it.
- **Undecided** is neither, with its reason, and is never counted as covered.
- **An input that no condition reads** is tried at the same values as any other input of its kind, but no bucket depends on it, so the answers shown may vary with it; see above.
- **A rule that reads an `ASSUME`** is not covered, because an input cannot supply one.
  A rule whose body is wrapped in `WHERE` or `LET` is covered only if it returns true or false.
- **Only this file's rules.**
  Rules in imported files are called, but not covered.

## Related

- [`l4 prove`](proving-assertions.md) answers a different question: whether an assertion you wrote holds for every input.
  The two share z3; `l4 prove` also asks cvc5, where it is installed, about an assertion z3 gave no answer to, and `l4 coverage` does not.
- [`l4 export catala`](../../exports/catala.md) uses the same buckets to decide which inputs to test its output at, and to check the Catala it writes against L4.
- The same exit-status and closing-line conventions as [`l4 explore`](../../reference/regulative/explore.md) apply: the last line says what was not done.
