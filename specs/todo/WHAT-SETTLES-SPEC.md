# Specification: which facts settle a rule (`l4 settles`, legalese/l4-ide#1742)

**Status:** proposed, 2 January 2027; nothing of it is built.
What would make it true: the pull requests of §9, which start after the mends of `l4 verify` and `l4 prove` of that week.
Two designs were made by agents who did not see each other's work, and a third, who had no part in either, attacked both and made this one (§11).
Decided by Claude 2027-01-02, pending Meng's review.

Read against `unstable` at `32894f1b6c`.
Measured with z3 4.16.0 and an `l4` whose `L4/Prove/Lower.hs` and `LSP/L4/Analysis/` are byte-identical to that commit's, by scripts that are not in the repository.
`lowerValues` (§5) is written as a sketch and not compiled.

## 1. The one sentence

> **A set of facts settles a rule on a set of cases when no two of those cases agree on every fact in the set and differ in what the rule comes to.**

A _case_ gives a value to every input of the rule: its parameters and the section `GIVEN`s it reads, at one moment.
A _fact_, a _condition_ and the rule are one kind of thing: an expression over the inputs, with an _outcome_ at each case.
An outcome is the evaluator's `ReductionOutcome` with its message dropped: a value, a refusal, or an error.
Two cases that agree on every input are one case, so the inputs always settle.
This is Padoa's test for definability; where it fails, the two cases are shown.

| Question                                      | The sentence, with                                                 |
| --------------------------------------------- | ------------------------------------------------------------------ |
| 3. what is settled, given what I know         | the cases that fit what is known, and no facts                     |
| 3. are the facts that I name enough           | every case, and those facts                                        |
| 1. the minimal sets, and what is never needed | every case; the sets that settle and can lose no fact              |
| 2. the order of asking                        | a tree: at each leaf, the facts asked settle the rule on its cases |

What is known is a list of expressions with their outcomes; the author's constraint (`--assuming`) is one more entry.

## 2. The laws

The facts are finitely many, as the inputs of a rule are.

1. **More never unsettles** (property test, Lean): more facts, finer facts, fewer cases, or a coarser outcome of the rule.
   Coarser facts can unsettle: a fact that refuses for one of two reasons may be enough with its reasons and not without them.
2. **Duality** (property test, Lean): a set settles exactly when it meets, for every two cases that differ in the rule, the set of facts on which they differ.
   So the minimal settling sets are the minimal hitting sets (a set is minimal when no fact can be taken out of it, and smallest when none has fewer facts), and a fact is in no minimal settling set exactly when it is in no minimal difference set.
   Where all the facts together settle the rule, a fact is in every settling set exactly when two cases that differ in the rule differ in it alone.
   Without that condition no set settles, and "in every set" is true of every fact and says nothing.
3. **Independent inputs** (Lean, the main claim; property test against the planner's diagram): if the facts are the inputs, and what can occur is a condition on each input by itself, the one minimal set is the inputs in which two cases that differ in the rule can differ alone.
   For yes-or-no inputs they are the variables on which the reduced diagram branches.
   Several minimal sets come only from a constraint that joins inputs, or from a fact drawn from others.
   Then a fact that is in no minimal set is never needed, and can still save a question: a fact that says which of three others decides the case is in none, and asking it first takes two questions where the three take three.
   So `--given` on an input keeps this law, and `--given` on a drawn fact, or `--assuming`, can break it.
4. **Trees** (Lean, property test): in a sound tree a branch sorts cases only by something that the facts asked so far settle on the cases at that branch, and at every leaf the facts asked settle the rule on the leaf's cases.
   Whoever answers the questions as a case does then ends at that case's leaf, with its outcome.
   Such a tree exists with a worst case of at most the size of any settling set, and no sound tree, however it sorts answers, is shorter than the shortest in which every answer is a branch of its own.
   So a bound found with a branch for every answer holds for every order, and a bound found while sorting only by the rule's own conditions holds for orders of that kind alone: another order can be shorter.
5. **Engines agree** (property test): two engines answer one question alike, and every two cases shown are such a pair to the evaluator.

The laws are about functions and sets: Lean needs no model of the evaluator.
Laws 1 to 4 are proved there, for facts and rules as functions, but for the sentence on the diagram in law 3; each condition has an example that meets it and one that refutes the law without it.
Nothing is proved of the Haskell or of an engine.
Three sentences of the first version were false, and stating or proving the laws found them: that a coarser outcome never unsettles, that a bound on the questions holds for every order, and that a fact in no minimal set never matters.

## 3. Facts, conditions and answers

By default the facts are the inputs, and each field of an input that is a record, down to what is not a record.
A choice, a `MAYBE` and a list are one fact each.
`--fact RULE` adds a rule of the same inputs: a document, a total, the days between two dates.
A condition that the rule tests (`L4.Coverage.Rungs.conditionsOf`) is not asked: it sorts the answers.
A tree may branch on it once the facts asked settle it, which is the sentence again with the condition in the rule's place.
So no code works out which inputs a condition reads, and a rule whose answer is an amount ends in "the wage? That settles it."
Two refusals are one outcome whatever their reasons, which are printed; the lowering does not carry them.
The outcome is the engine's type parameter.
A claim is worked out with the outcomes that it is reported for and never carried over from finer or coarser ones, since law 1 goes one way for the rule and the other way for the facts.
A run that does not end is no outcome: "not worked out".
Where the rule reads the clock, every case is at one moment (`atTime`), and the report opens "as at 2 January 2027".

## 4. Types and functions

```haskell
-- jl4-core, L4.Settle: no solver, no evaluator, no syntax (about 200 lines)
data Found a = Found a | None | NotWorkedOut Text
data Ask e o = Ask { known :: Map e o, agreeOn :: Set e, differOn :: e }
data Engine m e o c = Engine
  { pairs   :: [Ask e o] -> m [Found (c, c)]  -- two cases that fit, agree on these and differ on that
  , cases   :: [Map e o] -> m [Found c]       -- a case that fits
  , comesTo :: c -> e -> o
  , restsOn :: [Text] }                        -- what each None of this engine rests on
orElse   :: Monad m => Engine m e o c -> Engine m e o c -> Engine m e o c
given    :: Monad m => Engine m e o c -> e -> Map e o -> Set e -> m (Settled o c)                   -- question 3
minimal  :: Monad m => Engine m e o c -> e -> Map e o -> [e] -> Limit -> m (Sets e c)               -- question 1
order    :: Monad m => Engine m e o c -> e -> Map e o -> [e] -> Map e [o] -> Limit -> m (Order e o) -- question 2
```

Both primitives take a list: a solver answers a batch in one run, as `Together.hs` and `l4 coverage` do with `push` and `pop`.
`minimal` first asks, in one batch, for each fact whether the others settle the rule.
The facts asked about are the inputs, with or without more, so together they settle the rule, and law 2 applies.
The pairs found give the facts in every set; if those settle, they are the only minimal set (law 2): the whole answer for independent inputs, in one more question.
Otherwise it takes the minimal hitting sets of the difference sets so far, asks whether each settles, narrows each new pair, and ends when every minimal hitting set settles.
`order` is given all the facts, and not only those of the minimal sets (law 3).
It asks whether there is a tree of depth d, for d from 0, and returns the tree, or the depth it proved is needed and the size of the smallest set.
Ties go to the order in which the rule lists its inputs.
Where the shortest is not proved, `order` returns the facts of the smallest set in the order in which the rule lists them, each branch ending where the rule is settled.
That tree is sound (law 4), needs no rule of thumb, and is printed as one order that works and not as the shortest.

**Engines**, each for what no other does:

- **Cases** (`L4.Settle.Cases`, about 150 lines): the evaluator at a list of cases, and a search of the table.
  Given every case (inputs of finitely many values, 4096 cases at most), its `None` is certain, with no solver and no lowering.
  Given sample values (`L4.Prove.Values`), it finds pairs and passes the rest on. It also replays the solver's cases.
- **Solver** (`LSP.L4.Analysis.Settle`, about 250 lines with the report): numbers, dates, and more cases than a table holds.
- **Diagram** (`L4.Decision.Settle` in `jl4-query-plan`, about 70 lines, third pull request): more yes-or-no facts than a table holds where there is no solver, in the service and the browser.
  Law 3 says what the planner's `determinedFromRoot` and `support` compute today; they are tested against the Cases engine.

The ladder is ``cases `orElse` diagram `orElse` solver``: exact engines first and the solver above (ruling of 2 August 2026), as `l4 prove` puts its evaluator before its solver.
Command and text: `jl4/app/L4/Cli/Settle.hs`, about 90 lines. Product code about 700 lines; tests about 350.

## 5. The one seam with the prover

`lowerValues :: ProveEnv -> Int -> [Input] -> Text -> [(Type' Resolved, Expr Resolved)] -> Either Text (Obligation, [(SExpr, SExpr)])`

It is `lowerAtoms` with each expression read at its own sort and not at BOOLEAN: 14 new lines and 9 changed in `Lower.hs`, with `lowerAtoms` its BOOLEAN instance.
The second case is made neither in `Lower.hs` nor by renaming a script: it is a second list of `Input`s with names of their own, and the same expressions over them (`fmap` on `Expr`).
Where the two cases agree on an input, both use one `Input`, and the lowering's own tables write what depends on it once; agreement on any other fact is an equation between its two values.
Measured on Commons' `the last day of a period of months` (BGB § 188): two cases written apart with every input equated, no answer from z3 in 40 s; shared inputs, `unsat` in 0.06 s.

The script-wide symbols that A feared are how a refusal is told from an error: each question is asked with `|l4.refused|` false and then true, as `neverAnswers` does.
That is exact for the rule; a fact that can both refuse and raise is told apart only by the replay, and a pair that does not replay is "not worked out".
A script that reads a depth symbol puts "where no rule calls itself deeper than 20" in `restsOn`.
An unknown of the lowering has a value of its own at each case, so it can add pairs and never hide one.
If `Lower.hs` must stay untouched, the same questions go through `lowerAtoms` as it is, as `e EQUALS z` with `z` a further input.

## 6. What the user sees

```
$ l4 settles sickpay.l4 --decision `the employer may stop sick pay` --fact `the consultation record`

5 facts, 16 cases, each worked out.

Enough in every case, with nothing to spare
  1. the doctor's finding; the consultation record                       (the smallest)
  2. the doctor's finding; whether a committee exists; whether the committee was consulted;
     whether the worker was consulted
No other set. Needed in both: the doctor's finding. Never needed: nothing.

Fewest questions: 2 in the worst case
  the doctor's finding?
    not fit -> settled: FALSE
    fit     -> the consultation record?
                 no consultation -> settled: FALSE
                 a consultation  -> settled: TRUE

$ l4 settles sickpay.l4 --decision … --on `the consultation record`
  no consultation -> settled: FALSE
  a consultation  -> not settled. Two cases that agree on it:
                       the doctor's finding: fit     -> TRUE
                       the doctor's finding: not fit -> FALSE
```

A number and two dates: nothing without a certificate or in the first 3 days, six tenths of the wage to day 30, then the wage; a refusal for a day before the first.

```
$ l4 settles sickday.l4 --decision `sick pay for the day`

5 facts. Asked of z3 4.16.0, for every wage and every date.

Enough in every case, with nothing to spare
  1. the certificate; the first day of sickness; the day claimed; the daily wage
No other set. Never needed: the department.

Fewest questions: 4 in the worst case, among orders that sort answers by the rule's own conditions
  the certificate?
    none -> settled: 0
    one  -> the first day of sickness? the day claimed?
              before the first day    -> settled: the rule refuses ("the day claimed is before …")
              fewer than 3 days after -> settled: 0
              3 days or more          -> the daily wage? That settles it.
```

The sets, depths, trees and verdicts are as measured; the wording is the design's.
`--given FACT=VALUE` gives what is known, and is answered as `--on` is.
JSON, one object: `facts`, `as_at`, `engine`, `rests_on`, `enough`, `complete`, `in_every_set`, `never_needed`, `pairs`, `order`, `not_worked_out`; an outcome is `{"gives": v}`, `{"refuses": reason}` or `{"raises": message}`.
Names: `l4 settles`, since to a lawyer `settle` is to compromise a claim; `--decision` as in `l4 coverage`.

## 7. What may be claimed

| Words                                                                              | Evidence                                                                  |
| ---------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| "not settled", "not enough"                                                        | two cases, each run by the evaluator                                      |
| "enough in every case"                                                             | every case worked out, or `unsat` under both readings; `rests_on` printed |
| "nothing to spare"                                                                 | a pair for the set less each fact                                         |
| "the smallest"                                                                     | that one "enough", and law 2 over pairs the evaluator ran                 |
| "no other set", "never needed"                                                     | the loop of §4 ran to its end                                             |
| "fewest questions: n"                                                              | the search below n ran to its end, with a branch for every answer         |
| "fewest questions: n, among orders that sort answers by the rule's own conditions" | the search below n ran to its end, sorting by those conditions            |

`unknown`, a time-out, or the limit of questions (400 for the sets, 4000 for an order) withdraws only what rests on it: "not worked out", with the reason.
An order that is not proved shortest is printed as "one order that works: at most n questions; no order that sorts answers by the rule's own conditions does with fewer than d".
The words "that sorts answers by the rule's own conditions" are left out only where every answer had a branch of its own.
A tree of more than 40 lines is not printed whole: the first question is, and `--given` goes on from its answer.
With `--assuming`, each "enough" is asked again without it, and a line that needs it says "this rests on …".
Following AGENTS.md §3.3, the pull request says that laws 1 to 4 are proved of the sentence, and that an engine's faithfulness to the evaluator is tested and not proved.

**Measured, one solver run for each batch.**
Question 1 on 20 inputs, yes-or-no or numbers and dates: 21 questions, 0.05 s; on 10 inputs and 5 documents, with 32 minimal sets: 239 questions, 1.6 s; on a product and a quotient of two inputs that are also facts: 26 questions, 0.4 s.
Question 2 is exact to about six facts through a solver (5 facts and 4 conditions: 172 questions, 0.9 s).
On 20 inputs it stopped at 1500 questions with "at least 2, at most 18", and on the South Australian land tax scale from Commons (9 fields; sets in 10 questions, 1.4 s) at 2500 with "at least 6, at most 9".
The three Commons rules were drawn with a fixed seed and are small: the yes-or-no one had three limbs.
On BGB § 193 (a date, a list of dates, a yes-or-no), five questions put by hand through `l4 prove` took 1.2 s.
What helps a lawyer there is what drops out on an answer: no declaration is due, and the holidays are not needed.
Where everything matters, question 1 says so in one line and question 2 says little.

## 8. Left out on purpose

- Costs, likelihoods, the average number of questions, and an order chosen by a rule of thumb: when a ruling names the measure.
- The moment as a fact ("does it matter what day it is"): one more input, when asked for.
- "For which salaries is it settled": the conditions say it in the rule's words.
- Lists taken apart, and contracts: a different set of cases.
- The planner's move onto this notion: user-visible, so a bench card first.

**Where a special case would first grow.**
In the order, for a fact with too many answers: §3 prevents it, since a condition is used by the sentence and not by an analysis of what it reads.
Admitted: the two readings of a refusal (§5), which cost exactness only for a fact that can both refuse and raise.

## 9. Pull requests

1. `L4.Settle` with its laws as property tests over generated functions; the Cases engine for inputs of finitely many values; `l4 settles` with text and JSON; the reference page and glossary entry. No prover code. A rule with a number or a date answers "not worked out".
2. `lowerValues`; the solver engine; sample values before the solver; conditions as sorters; `--assuming`.
3. The diagram engine, and the planner's answers tested against law 3.
4. After a ruling: the planner on this notion.

## 10. Tests

- Laws 1 to 4 on generated functions, with an engine that is a Haskell table.
- **The definition as oracle:** every subset asked outright, on every rule of at most 10 facts. It caught the third reader's first loop, which stopped early and called three needed facts never needed.
- Law 5 on generated L4 rules, Cases against solver; and against `l4 prove` on rules that always give a value.
- **An amount:** `order` on the sick-pay-for-the-day rule must end. A's leaf, "the answer is one value", never ends there.
- **Three kinds:** a rule with a `REFUSE` and a division by an input: two refusals agree, a refusal and an error differ. A read the kind off `Ends`, which holds none. B took the two for one, from a script of an older lowering (`l4_pay`, `l4def_pay`) that `l4 prove` does not run at this commit; the `l4` on `PATH`, which A used, still wrote it.
- **An input that is never read is never needed**, on the BGB months rule. B's second copy gets no answer there even with every name renamed, and renaming the input symbols alone, as written, leaves the rule's value one name in both copies.
- "Cannot occur" for a region with no case; no pair shown that does not replay; readable cases first (`inPlainValues`: the solver offered a rate of −1); the order over four conditions in under 2 s (A: 37 s, a process for each question).

## 11. What was taken from where

| Decision    | Taken                                                                                  | Why                                                       |
| ----------- | -------------------------------------------------------------------------------------- | --------------------------------------------------------- |
| A condition | B: it sorts answers; any rule may still be named as a fact                             | a clerk looks up a date; only this ends on an amount      |
| The outcome | A: three kinds; neither: the engine's parameter                                        | the evaluator gives three, and the lowering can tell them |
| Engines     | B: table first; A: the diagram, but third; neither: the table on samples, and `orElse` | the table needs no prover, finds pairs, and replays       |
| Interface   | A: a case and a pair over known answers; neither: lists, and what to differ on         | B's `tests` is the same primitive asked of a condition    |
| Seam        | B: `lowerTerms`; neither: the second case as shared `Input`s                           | true to `lowerAtoms`; 40 s against 0.06 s                 |
| Batching    | neither: list primitives, `push` and `pop`                                             | the code's own practice                                   |
| The sets    | both: hitting sets; neither: the leave-one-out batch first                             | n + 1 questions for independent inputs                    |
| The order   | B: exact search, leaf by law 4; neither: deepening, "at least, at most"                | honest at 9 and at 20 facts                               |
| Names       | A: `settles`, `--on`, `--given`; B: `--fact`, `--assuming`; neither: `--decision`      | one set, and the option that exists                       |
