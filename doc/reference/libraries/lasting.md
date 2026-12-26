# lasting

A duty that something **is so** from one day to another, such as staying insured.
Import it with `IMPORT lasting`.

"The employer shall maintain insurance."
"The company must keep a register."
"No works during the exams."
Each is about what goes on between two acts, and L4 sees only the acts.
Say when the works start and never that they stop, and a ban on starting them during the exams finds nothing wrong.
This library follows the state for you, from act to act.

```l4
IMPORT lasting

DECLARE Person IS ONE OF Employer, Insurer
DECLARE Step IS ONE OF
    `take out a policy` HAS `last day of cover` IS A DATE
    `cancel the policy`

GIVEN step IS A Step
GIVETH A `Change`
`what each act does to the cover` step MEANS
  CONSIDER step
  WHEN `take out a policy` day THEN `in order at least through` day
  WHEN `cancel the policy`     THEN `out of order`

GIVETH A DEONTIC Person Step
`stay insured` MEANS
  `lasting duty` WITH
    `liable, whoever acts`     IS Employer
    `what each act changes`    IS `what each act does to the cover`
    `watched from`             IS YMD 2027 1 1
    `at first it is`           IS `out of order`
    `must be in order from`    IS YMD 2027 2 1
    `must be in order through` IS `no end`
    `if it is out of order`    IS `one failure ends the duty`
    `the consequence`          IS BREACH BY Employer BECAUSE "not insured"

#TRACE `stay insured` AT YMD 2027 1 1 WITH
  PARTY Employer DOES `take out a policy` (YMD 2027 12 31) AT YMD 2027 1 20
  WAITUNTIL (YMD 2028 1 5)
```

The policy runs out and nobody says so.
The answer is a breach on 31 December 2027, the last day on which it could have been renewed.

**Example:** [lasting-example.l4](lasting-example.l4)

A draft.
That the library comes before a form of its own in the language was ruled by Meng on 26 December 2026, with the rules marked below; the names were chosen by Claude on 27 December 2026, pending Meng's review.

## What it means

- **By the first day it must be in order.** What is wrong before that day can be put right to the end of it.
- **From then on, the act that puts it out of order is the failure**, on that day, also when it is put right the same day. (Ruled.)
- **An act that nobody reported has not happened.** Works that started go on until somebody says that they stopped. (Ruled.)
- **The person named is liable, whoever acts.** If the insurer cancels the policy, the employer is in breach. (Ruled.)
- **The first day and the last day are both inside.**

## The inputs

| Input                        | What to write                                                                                      |
| ---------------------------- | -------------------------------------------------------------------------------------------------- |
| `` `liable, whoever acts` `` | The person who answers for it.                                                                     |
| `what each act changes`      | Your own rule: what does this act do to the state? Its answers are in the next table.              |
| `watched from`               | The day from which acts are followed. It has to be the day on which the duty begins to run.        |
| `at first it is`             | How things stand on that day: `out of order`, `in order until changed`, or in order through a day. |
| `must be in order from`      | The first day on which it has to be in order.                                                      |
| `must be in order through`   | The last day, or `no end`.                                                                         |
| `if it is out of order`      | How a failure counts: see [below](#one-failure-each-failure-or-days-to-put-it-right).              |
| `the consequence`            | What follows a failure: a `BREACH`, or a duty such as a penalty.                                   |

All the days are numbers, or all are dates.

What an act can do to the state:

| Answer                          | When                                                                    |
| ------------------------------- | ----------------------------------------------------------------------- |
| `no change`                     | The act has nothing to do with it.                                      |
| `out of order`                  | The works start; the policy is cancelled.                               |
| `in order until changed`        | The works stop; the register is set up.                                 |
| `in order at least through` day | A policy is taken out. Cover that runs longer already is not shortened. |
| `in order only through` day     | One policy is changed for another. Whatever ran before is replaced.     |

A state that ends by itself has to be given its last day.
No act says that a policy has run out, so a rule that waited for one would never see it.

## One failure, each failure, or days to put it right

- `one failure ends the duty`: as with a ban, the first failure is the end of it.
- `each failure counts`: the duty goes on, and once things are in order again the next failure counts too. This is what an Act usually means.
- `` `days to put it right` 2 ``: it is a failure only when the two days have passed, and the duty goes on. The days are counted as a `WITHIN 2` is: works that start on day 12 can stop on day 14.
  Each cure starts the time again, so works that stop and start every other day are never a failure under it.

## Ending a contract over it

[An ending line](../regulative/UNTIL.md#ending-for-cause) can ask what became of the duty that follows a failure.
So let the consequence be a duty, and ask about that:

```l4
GIVETH A DEONTIC Person Step
`insured, or the contract can end` MEANS
  UNTIL PARTY Insurer DOES `end the contract` PROVIDED OUTSTANDING (PARTY Employer MUST `pay the penalty`)
    `insured or a penalty`
```

A penalty that is already owed stays owed when the contract ends.
If the consequence is a plain `BREACH`, there is nothing left to end.

## What a run shows

**A trace records what happened, and not who proved it.**
Whether the works really stopped is for whoever writes the trace.

A failure is printed as the consequence you wrote.
A duty that is not disturbed prints as the rule that watches it, and not as "insured":

```
UNTIL ANY PARTY DOES act PROVIDED (`changes it` OF act, THE TIME OF THE ACTION, last)
  PARTY Contractor MAY act PROVIDED FALSE WITHIN 8 HENCE FULFILLED
HENCE (`changed by` OF act, THE JOIN, last)
```

Read it as: in order so far, watched for another 8 days, and the next act that changes something decides.
[`l4 lts`](../regulative/lts-list.md) says of the same duty by when somebody would be in breach if nothing happened.

Reading a word such as [`KEPT`](../regulative/norm-log-read.md) of a lasting duty does not work.
`KEPT` asks whether one ban was held to its last day; a lasting duty is not one ban, and has no action of its own to name.

## What it does not do

- **The past.** It sees only what happens after it begins. If it begins on another day than the one in `watched from`, it refuses to answer and says why. A duty that begins later in a contract has to be told how things stood on that day.
- **Several of a kind.** It knows one state. With two policies running, cancelling one of them is taken for the end of all cover: a breach, and wrongly.
- **One state for two clauses.** Each clause follows its own copy.
- **How long it lasted.** A fine for each day has to be worked out another way.
- `l4 explore` does not follow a contract with a lasting duty in it, and says so.

"Act honestly at all times" is not a lasting duty.
No act starts honesty, and each dishonest act is a breach by itself: write a ban, with an [`UNTIL`](../regulative/UNTIL.md) for the end of the office.

## Without the library

The rule is written with [`UNTIL ANY PARTY`](../regulative/UNTIL.md), and you can write your own.
Three drafts made by hand for the first version were wrong, and none of them gave a warning: one answered `FULFILLED` for works that stopped on day 7 and started again on day 8.
The design, and the texts it was tried on, are in `specs/todo/LASTING-DUTIES-SPEC.md`.
