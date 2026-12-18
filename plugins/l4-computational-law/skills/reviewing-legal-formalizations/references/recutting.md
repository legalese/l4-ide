# Re-cutting a passage in L4

To re-cut a passage is to write it again in the form that L4's semantics gives it, so that each fault in [fault-classes.md](fault-classes.md) is harder to write, or shows up when the file is checked.
It is not a translation of the author's code: start from the source, because the author's formalization is the thing under review.

## The steps

1. **Segment the source into sentences that do a job.** For each, say in a phrase what the words do: impose a duty, state a condition, give a power, fix a state, deem a fact, count a period, define a term, save a right.
   The phrasebook ([source-patterns.md](../../../../l4-computational-law/skills/writing-l4-rules/references/source-patterns.md)) is keyed on this question, and most encoding mistakes are in the answer and not in the syntax.
2. **Read the formalization back into English without the source beside you.**
   Say what it asserts about a concrete case.
   Then set that beside the source, sentence by sentence: where they differ is where the review starts.
3. **Name each difference with a class** from [fault-classes.md](fault-classes.md), and quote the words that show it from both sides.
   If the source has two readings and the formalization took one without saying so, that is not a fault in itself: it is an unrecorded fork, so record it.
4. **Choose the L4 shape** from the job, not from the word: a state or a test is a `GIVETH A BOOLEAN` (or a function to an enum); a duty is a `DEONTIC` with a `PARTY`, an act and what follows; a period is a function of dates; an unknown is a `MAYBE`; something the encoding will not answer is a `REFUSE`.
   Entry points: [source-patterns.md](../../../../l4-computational-law/skills/writing-l4-rules/references/source-patterns.md) by what the source says, [drafting-patterns.md](../../../../l4-computational-law/skills/writing-l4-rules/references/drafting-patterns.md) by the shape you want.
5. **Write nouns first.** Declare what the words describe (the conduct, the effect, the notice) as records and enums, put each quality on the thing the words attach it to, and keep the source's words in the names and in comments with `@ref`.
6. **Write the discriminating example for each fork and each fault.** It is a concrete case whose answer differs between the original and the re-cut, or between the two readings, kept as `#ASSERT`s.
   A re-cut with no such case has not shown that it differs from what it replaces.
7. **Check it.** `python3 -I assets/passes_lsp.py --run --main FILE.l4` ([SKILL.md](../SKILL.md), "What passing means").
   Then break one assertion on purpose and see that the run goes red: an assertion that cannot fail is not a test.

## Four worked reviews

Each one starts from a short extract of a public statute, a formalization of the kind this skill is asked to review, and the L4 that came out.
The formalizations are constructed to show the fault and are not taken from any project. The files teach shapes: take every fact, number and rule from the passage under review, never from an example file, which is not the Act.
The extracts are from the Anti-social Behaviour, Crime and Policing Act 2014 and the Consumer Rights Act 2015 (UK), read from a consolidated copy and not from the official pages, and the files say so under the Open Government Licence v3.0.
All four files check clean with `l4 check` and run with every assertion satisfied on `main` builds 1.7.115 and 1.7.116 and on a development build of `l4` (its `--version` prints `dev`), measured 2026-12-15. The two that count dates need `main` build 109 or later: builds 98 to 108 have no `YMD` and reject them.

### 1. One word, two nouns (S1) — [cpn-attribute-on-the-noun.l4](../assets/examples/cpn-attribute-on-the-noun.l4)

_As formalized._

```text
can_issue(c)  = c.detrimental and c.persistent and c.unreasonable      # s 43(1)(a), (b)
ground_persistent(c) = not c.persistent                                  # appeal ground, s 46
```

_Diagnosis._ S1. Section 43(1)(a) says the **effect** is "of a persistent or continuing nature"; the appeal ground says the **conduct** "has not been of a persistent or continuing nature".
One field called `persistent` makes them the same fact.
_Re-cut._ `Effect` and `Conduct` are separate records, the quality is a field of `Effect`, and the persistence ground is written twice, once per reading, because the text does not say which is meant.
_Discriminating example._ One act, once, whose harm continues: it meets s 43(1)(a), and on reading A it also makes out the appeal ground.
_Not checked._ The other four grounds, the rest of s 43, and whether the mismatch is intended; it is a candidate drafting inconsistency in a consolidated text, not a finding about the Act.

### 2. A sentence with no addressee (F1) — [cpn-effect-pending-appeal.l4](../assets/examples/cpn-effect-pending-appeal.l4)

_As formalized._

```text
duty(council, suspend(requirement))  when appeal_in_progress and kind != "stop"
```

_Diagnosis._ F1 and P1. The words say a requirement "remains in effect" or "is of no effect"; they do not say who suspends anything.
The formalization invents the council, and then has a breach if the council does not suspend.
_Re-cut._ `a requirement of the notice is in effect` is a `GIVETH A BOOLEAN` over the kind of requirement, the stage of the appeal and whether the court ordered otherwise.
_Discriminating example._ The same notice at four moments: no appeal, appeal pending, withdrawn, determined.

### 3. "Must be taken" (C2, T1) — [crua-presumption-with-rebuttal.l4](../assets/examples/crua-presumption-with-rebuttal.l4)

_As formalized._

```text
nonconforming_at_delivery = (found_on - delivered).days <= 182
```

_Diagnosis._ C2: the exceptions in the next subsection are gone, so a presumption has become a fact. T1: 182 days is not "six months beginning with the day", and the count is off at the ends.
_Re-cut._ A function over the facts with the exceptions as inputs, and the last day of the period computed from the calendar.
_Discriminating example._ The delivery day, the last day, and the day after; then each exception on its own, inside the period.
_Not checked._ How the six months are counted when the delivery date has no corresponding date six months on (a 31st); that is a fork the text does not settle and the file does not decide.

### 4. A period that starts when several things have happened (T1, T4, C1) — [crua-time-limit-from-the-latest-event.l4](../assets/examples/crua-time-limit-from-the-latest-event.l4)

_As formalized._

```text
deadline = delivered_on + 30 days
```

_Diagnosis._ T1: the period starts "after these have all happened", from the **latest** of three events, one of which applies only where the contract requires installation, and the count starts on the first day **after** it.
C1: when an event has not happened, no period is running, and a date computed from a missing value would be a guess.
_Re-cut._ A function from the events to `MAYBE DATE`: `NOTHING` while any required event is missing, otherwise the latest event plus 30.
_Discriminating example._ Ownership passes after delivery; installation is notified later still; installation is required and not yet notified; and, for T4, a consumer who rejects before any of it has happened (the limit does not bar that).
_Not checked._ The shorter period for perishable goods and the stopping of the clock during a repair; they are named in the file as out of scope.

## What a re-cut must hand back

- The L4, in a code block or a file, that has passed `passes_lsp.py` with the command and its output line.
- For each fault: the class, the quoted words, and who would be treated differently.
- For each fork: both readings, the one taken, and the case that tells them apart.
- What was not checked, in a list.

[SKILL.md](../SKILL.md) has the report template.
