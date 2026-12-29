# Duties about what goes on: must be so, from one day to another

What is built, for a reader who starts from `main`: [`specs/as-built/lasting-duties.md`](../as-built/lasting-duties.md), checked against `unstable` 3e958e4345 on 2026-12-29.
From here on: the design record. Where it differs from that page, the page is right.

**Status: the way is ruled, the details are assumed, and the rule is in the library: `jl4-core/libraries/lasting.l4`, with the page `doc/reference/libraries/lasting.md`.**
§1 gives the rulings, and §2 says of each rule whether it is ruled.
It rests on `UNTIL-SPEC.md`: the rule is written with `UNTIL ANY PARTY`.
What is said here to come out is printed by `jl4/examples/ok/lasting-duties.l4`, which holds the table of §2 and the texts of §5, and `jl4-core/test/LastingSpec.hs` holds the rule against a second program (§9).
This page owns the subject: a later ruling on it is recorded here.
It answers the rest of issue #1201, with `UNTIL-SPEC.md`.

**Words used here.**
A _state_ is something that is so for a time, such as works going on, a register being kept, or an employer being insured.
An act can _break_ it or _mend_ it.
`HENCE`, `LEST`, `MUST`, `SHANT` and `MAY` are explained in `UNTIL-SPEC.md`.

## 0. In one page

L4 sees acts, each at one moment.
It has no way to say that something **goes on** between two of them, so it cannot be asked whether it still does.
Noisy works are banned during the exams, days 10 to 20.
They start on day 5, and nobody reports that they stop.
L4 sees no breach on day 15, and answers `FULFILLED` at the end.

**What it is to mean**, for a state that must be so from one day to another:

> By the first day it must be so. From then on, the act that changes it is the breach.

The works are a breach on day 10.
Works that start on day 13 are a breach on day 13.

It is to be had first as **one rule in a library**, for any contract and any acts, and not as new words in the language.

## 1. The rulings

Meng's, of 26 December 2026.

**Card LASTING: accept, option A** ("Open Rulings" bench, claude.ai artifact `H5KduqPLFBoPaZtsB8pQGc`, collection `gm-openrulings-1226`).
The conditions that bear on this page, in short and with the card's numbers:

- **1.** Where a state must first be brought about, two rules: a duty to start, with a time limit (an input if the Act gives none), then the ban on ending it.
- **2.** New encodings are written now with a ban on the act that ends the state; the older ones are rewritten once, when `UNTIL` exists.
- **4.** The banned act is named as the lapse itself, and never as a report that carries yes or no.
- **5.** The encoding guide shows how such a rule prints, and says that a trace records what happened and not who proved it.

Written before opening the recommendation: _"Can we shoehorn these semantics into our RECORD/RECALL mechanism as a stopgap workaround?"_ (§4).

**Card STAMP**, on acts that take time: _"sometimes an action begins pauses, resumes and ends, giving at least four time points. If I say that I’m picking you up, I could be on my way; I could be just leaving; I could be arriving"_ (§3).

**Five answers**, 05:29:07Z:

1. The library rule comes first, and a form of its own in the language only if real texts need it.
2. A stop that nobody reported has not happened: the state still goes on.
3. The person whom the duty names answers for it, whosever act changed the state.
4. Broken and mended on one day is a breach, unless the clause gives time to mend.
5. `UNTIL ANY PARTY DOES …` is part of `UNTIL`'s own build.

## 2. What it is to mean

Rules 1, 4 and 7 carry Meng's second, fourth and third answers; the rest is assumed, not ruled.

1. **What starts goes on.** A state holds from the act that starts it to the act that stops it. If nobody reports that the works stopped, they are still going on. (Ruled.)
   An act can also put a state in order up to a day, as an insurance policy does. Then the day after is the first on which it is out of order, and nobody has to say so.
   As on the first day of the duty (rule 3), it can be put right to the end of that day: cover through 31 December and new cover on 1 January leave no gap. If nothing new comes, the breach is dated on that day, and time to put it right counts from it too.
   A calendar's days are meant: on a trace with hours, a gap of less than a day at the end of cover is not seen.
2. **It is followed from the start of the contract**, so a clause that begins on day 10 knows that the works began on day 5.
3. **What is wrong when the first day comes falls due that day**, like any deadline: it can be put right to the end of it.
4. **From the first day on, the act that puts it out of order is the breach**, at once, as with any ban, also when it is mended the same day. (Ruled.) Cancelling later on the same day does not undo it either, and a penalty stays owed when the contract is ended.
5. **Acts of one date count in the order written**, as everywhere in L4. Days are whole numbers here; on a trace with hours, "the first day" and "the last day" are moments: a break at 20.5 is outside a period that ends on 20.
6. **The last day is inside**, and the period can also end at an act (`UNTIL`), or with the contract (`EXPIRES`).
   Cover through the last day of the contract is enough: nobody is out of order on any day of it.
   What is out of order on that day, and had to be put right by then, is a breach.
7. **The person named answers for it, whosever act it was.** (Ruled.) CSL's duties work so: a party is "responsible that (but need not be in charge of)" an act (thesis, p. 41).
8. **The drafter says whether it is over after a breach.** `one failure ends the duty`: as with a ban. `each failure counts`: it goes on, and the next break counts again, as an Act usually means.
   Two penalties open at the same time are both met by one payment, unless the act says which it is for. That is so for any two duties in L4.
9. **Time to put it right is part of the clause.** "If it falls below 100, bring it back within 5 days": the duty goes on after each cure, to the end of its period.
   Two things follow, and a drafter who minds has to say so: each cure starts the time again, so works that stop and restart every two days are never a breach under "2 days"; and time given on the last day but one runs on past the end.

| period: days 10 to 20                                       | what happens                                                  |                                               |
| ----------------------------------------------------------- | ------------------------------------------------------------- | --------------------------------------------- |
| no works                                                    | started 5, never stopped                                      | breach, day 10, seen from day 11 on           |
|                                                             | started 5, stopped 10                                         | none                                          |
|                                                             | started 10, stopped 10                                        | breach, day 10                                |
|                                                             | started 12, stopped 12, the same on 13                        | breach, day 12                                |
|                                                             | started 5, an invoice on 7                                    | breach, day 10                                |
|                                                             | started by the owner on 14                                    | breach, day 14: the contractor answers for it |
|                                                             | started 12, the owner cancels later on 12                     | breach, day 12                                |
| works must be under way                                     | nothing                                                       | breach, day 10                                |
|                                                             | started 4, stopped 15                                         | breach, day 15                                |
|                                                             | started 2, stopped 5, started 9                               | none                                          |
| no works, 2 days to put it right                            | 12 to 14, and 16 to 17                                        | none                                          |
|                                                             | 12 to 14, and from 16 on                                      | breach, day 18                                |
|                                                             | from 19 on                                                    | breach, day 21                                |
| no works, or a penalty within 5 days, `each failure counts` | started 12, penalty paid 12                                   | none                                          |
|                                                             | started 12, not paid                                          | breach, day 17: penalty unpaid                |
|                                                             | started 12, penalty paid 12, stopped 13, started 15, not paid | breach, day 20: the second penalty            |

All of these are run in `jl4/examples/ok/lasting-duties.l4`.
The rule was also compared with the same meaning written as a program (§9).

## 3. An act that takes time is a small story with several states

"I'm picking you up" has no single moment, so it cannot be one act in a trace.
It is some acts, and several states between them:

| what happens             | on the way | driving | picking you up |
| ------------------------ | ---------- | ------- | -------------- |
| I leave                  | starts     | starts  | starts         |
| I stop for fuel          |            | stops   |                |
| I drive on               |            | starts  |                |
| I arrive                 | stops      | stops   |                |
| you get in, or I give up |            |         | stops          |

Meng's three answers, on the way, just leaving and arriving, are this table read across.
The contract says which it means: be on the way by six (a state, due at six), do not telephone while driving (a ban while a state holds), arrive by seven (a plain act).

**Pause and resume** need nothing more: `driving` stops and starts again.
A state's history is then a list of stretches, and the last may still be open.
Whether two stretches overlap, or one lies in the other, is a question for the library of Allen's relations; the two have to agree on whether the last day is inside.

**"Act honestly at all times" is not a state.** No act starts honesty, and each dishonest act is a breach by itself.
It stays a ban, with an `UNTIL` for the end of the office.

## 4. The rule, and today's `RECORD` and `RECALL`

**`RECORD` and `RECALL` can hold a state, but nobody asks.**
What was committed stays true until the next `COMMIT`, which is just what a state does.
But a `RECALL` is only looked at when the bound person acts.
Run: the register lapses on day 5 and it is on the record; with no act by the company there is never a breach, and with one on day 9 the breach is dated 9.

For a ban on an act **while** a state holds, such as telephoning while driving, that is enough: the person who telephones is the person asked.

**`UNTIL` asks.** The library rule says: this is in order until an act breaks it; then it is out of order until an act mends it, and that is due by the first day (§9).
It is written once, for any parties and any acts, and imported.
The encoder writes:

```
quiet MEANS
  `lasting duty` WITH
    `liable, whoever acts`     IS Contractor
    `what each act changes`    IS `what each act does to the quiet`
    `watched from`             IS 0
    `at first it is`           IS `in order until changed`
    `must be in order from`    IS 10
    `must be in order through` IS 20
    `if it is out of order`    IS `one failure ends the duty`
    `the consequence`          IS BREACH BY Contractor BECAUSE "works in the exams"
```

- `` `what each act does to the quiet` `` is the encoder's own question about an act: does it change nothing, put the state out of order, or put it in order, and then for how long?
  In the trial these were two questions, whether an act breaks the state and for how long it puts it in order.
- `` `watched from` `` and `` `at first it is` `` say on which day the rule begins and how the state stands then.
- The last input is whatever is to follow, a penalty as well as a breach.

Without `UNTIL`, the rule can be written by hand for one person's acts.
That is easy to get wrong with no warning: three drafts made for this page were wrong, one of them answering `FULFILLED` for works that stopped on day 7 and started again on day 8.

**What the library rule does not give:**

- **The past.** It sees only what happens after it starts. That no longer passes in silence: in a `HENCE` that begins on day 8, a rule that is watched from day 0 refuses to answer, and says why.
  The drafter then writes how things stood on that day, or asks the record, if a clause beside the contract has been writing it down.
  A drafter who writes the wrong state still gets a wrong answer, but it is there to be read.
- **One state for two clauses.** Each clause follows its own copy.
- **A number**, such as a balance, is handed on from step to step, and that is easy to get wrong: in an account that must hold 100, with five days to bring it back, a payment of 1 starts the five days again, and nothing says so.
- **Several of a kind.** Two crews start and one stops: are works going on? The rule says no.
- **How it prints.** An undisturbed duty is printed as the rule that watches it, in three lines (`UNTIL ANY PARTY DOES act PROVIDED …` over `PARTY Company MAY act PROVIDED FALSE …`), and nobody can read there that the register is in order.

## 5. Three texts

The texts are Singapore Acts, read in the consolidations of the Commons repository (<https://github.com/legalese/commons>); the encodings are cut down to the lasting duty.

### 5.1 A bank's capital

Banking Act 1970, s 9(3A) and (4): a bank "must at all times maintain" capital funds of at least a stated amount, and one that fails "must immediately notify the Authority".
It stands in for a loan covenant that has to be kept. Not every ratio is one: a published credit agreement asks for its leverage ratio only when a subsidiary is designated, which is a test at an act, an ordinary condition. An encoder has to see the difference.

```
`lasting duty` Bank `for the capital` 0 `in order until changed` 0 `no end` `each failure counts`
  ((BREACH BY Bank BECAUSE "capital below the minimum")
   RAND PARTY Bank MUST `notify the Authority` WITHIN 0 LEST …)
```

Reported at 1,400 on day 50 and notified that day; 1,550 on 80; 1,450 on 120 by the auditor, and not notified: three breaches, days 50, 120 and 120.

**Where it falls short:**

- **The number has to be reported as a level.** A dividend of 200 paid out of 1,600 changes nothing until somebody reports 1,400.
- **A late report is dated by the report.** "On day 90 it was 1,400", said on day 120, is a breach on 120. That is meant (§7), and an encoder should know it.
- **How long it lasted is not worked out.** Section 9(5A) adds a fine for every day the offence continues after conviction.

### 5.2 A register

Companies Act 1967, s 386AF(3): a company must keep a register of its registrable controllers, at the latest 60 days after the date on which the Part "applies or re-applies".

| what happens                                                                         | answer                     |
| ------------------------------------------------------------------------------------ | -------------------------- |
| the Part applies on 10, no register                                                  | breach, day 70             |
| set up on 70                                                                         | none                       |
| set up on 40, given up on 200, set up on 210, the Registrar finds none on 300        | breaches, days 200 and 300 |
| set up on 40; the Part ceases on 100 and applies again on 200; the register was kept | none                       |
| the same, but given up on 150                                                        | breach, day 260            |

The words "or re-applies" are the case of §4 in a real Act: a rule that begins late.
When the Part applies again, the rule begins afresh and has to know whether there is still a register.
So a clause beside it follows the register from the start and writes it down, and the rule asks the record.
Without that clause the answer is a refusal, not `FULFILLED`.

**Where it falls short:** about 20 lines go to following the state and to "while the Part applies"; with a named state both would be one line each.
A register that the Registrar finds missing is dated by the day it was found missing.

### 5.3 Insurance

Work Injury Compensation Act 2019, s 24(1): an employer must "insure and maintain insurance" under "one or more" approved policies.

| what happens                                           | answer                                       |
| ------------------------------------------------------ | -------------------------------------------- |
| a policy to day 365, never renewed, and nobody says so | breach, day 366, the first day without cover |
| renewed on 360 to day 730, never again                 | breach, day 731                              |
| renewed on 366 to day 730                              | none until 731                               |
| cancelled on 100, a new one on 110                     | breach, day 100                              |
| two policies, to 365 and to 400; one cancelled on 50   | **breach, day 50, which is wrong**           |

- **A state that ends by itself** is the first three rows. No act says that a policy has run out, and a rule that waits for one is silent.
  So an act that puts a state in order has to say for how long: not at all, for good, or up to a day. An encoder cannot leave the question out.
- **Several of a kind** is the last row. The rule knows one state, and "one or more" policies are a list. It errs towards a breach, but with no warning.
- "In respect of every employee" was not tried.

## 6. Later: a form of its own in the language

Proposed, and not to be built before real texts show the need.

```
STATE `works going on`                                      -- AT FIRST: not going on
  STARTS WHEN ANY PARTY DOES `start works`, `resume works`
  STOPS  WHEN ANY PARTY DOES `pause works`, `stop works`

PARTY Contractor MUST MAINTAIN NOT `works going on` AFTER 10 WITHIN 10
  LEST BREACH BY Contractor BECAUSE "works in the exams"
```

It would mean just what §2 says, and add what the library cannot give:
a state has a name that every clause shares, knows what happened before the clause began, may be `OF` somebody or something, and may be a number.
The checker would refuse an act that both starts and stops one state, and a condition that changes by the hour with no act, such as growing interest.
The answer could say "works going on since day 5".

**What it would cost.** A duty like this reads every party's acts, and two clauses that read one state have to be kept in order; they need checks and an order of their own.
The state has to be carried when a run goes on in a second call.
The explorer, the diagrams and the service have to show it.
No size is estimated.

The three texts found four things that the library leaves: an answer that can be read, a state that clauses share and that knows its past, several of a kind, and how long a state lasted.
The first three are what a named state would bring.

## 7. Which theory this follows

|                                    | the event calculus                                                             | the situation calculus                                                                           | CSL                                                                       |
| ---------------------------------- | ------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------- |
| what is given                      | what happened and when, and what each act starts and stops                     | what each action does                                                                            | what happened and when                                                    |
| a state                            | holds from the act that starts it until one that stops it                      | true or false after a sequence of actions; one axiom for each state says which actions change it | not in the language: a contract hands it on from step to step as an input |
| time                               | explicit                                                                       | not in its basic form: a situation is a history of actions                                       | explicit, a stamp on every event                                          |
| duties, blame, the day of a breach | not in the calculus itself; the contract language Symboleo uses its predicates | not in the calculus itself                                                                       | its subject                                                               |

**Follow the event calculus for states, and CSL for what is owed.**

- The event calculus works out what is true when from one run of dated events, and a trace is one run of dated events. `COMMIT` already behaves so.
- It keeps CSL's condition that a breach on a day depends only on what happened up to that day (Definition 2.2.1), as long as no act changes a state in the past. So "he worked from day 5 to day 25", reported on day 25, is judged as an act of day 25, as today.
- The situation calculus is about every sequence of actions that could happen. In L4 that is the explorer's work, and a state gives it more to ask.
- The literature on duties to maintain (Governatori and others) asks for the state at every moment. So does §2, from the first day on.

**Where L4 parts from the event calculus**: two acts of one date are taken in the order written, where the calculus has no order within a moment and lets a state start just after the act and stop just after it (Shanahan, p. 4).
What it has and L4 takes over: a state that holds at first, and events that a state sets off (p. 18), of which our deadlines are one kind.

## 8. Sources

- Murray Shanahan, "The Event Calculus Explained", <https://www.doc.ic.ac.uk/~mpsha/ECExplained.pdf>: what it computes, p. 2; when a state holds, p. 4; events set off by a state, p. 18.
- The situation calculus, in Reiter's version: <https://en.wikipedia.org/wiki/Situation_calculus>. That its basic form has no clock is inferred from that page.
- Guido Governatori, Joris Hulstijn, Régis Riveret and Antonino Rotolo, "Characterising Deadlines in Temporal Modal Defeasible Logic", AI 2007, LNAI 4830, pp. 486-496, for duties to maintain.
- Sepehr Sharifi, Alireza Parvizimosaed, Daniel Amyot, Luigi Logrippo and John Mylopoulos, "Symboleo: Towards a Specification Language for Legal Contracts", RE 2020, Table III: its predicates _happens_, _initiates_ and _terminates_.
- Tom Hvitved, _Contract Formalisation and Modular Implementation of Domain-Specific Languages_, PhD thesis, University of Copenhagen, 2012.

## 9. The rule, and how it is held to its meaning

The rule is `jl4-core/libraries/lasting.l4`.
Every name in it is assumed, not ruled.
A first set of names was shown to a reader who knew no L4, and the ones that reader could not tell apart or read two ways were changed; a second such reader then said rightly who is in breach, and for what, in eight stories.
That reader dated a lapse on the day after the last good one, where the rule then said the last good day; the rule now says what the reader said.

- **Its meaning is also written as a program** that knows nothing of the rule.
  It makes histories with two parties, unrelated acts, late starts, acts that break and mend at once, a breach or a penalty in one or two steps, the second by the other party too, and an ending of the whole contract, and says on which days the duty fails.
  On 27 December 2026 the two agreed on 4,000 new ones, 2,448 of them in a contract with a last day; 1,221 had a breach.
- **`jl4-core/test/golden/lasting-cases.l4`** keeps 258 histories, most of them in one call and in two.
  Sixteen copies of the rule, each with one thing wrong, get some of these wrong, and `LastingSpec` checks that they do.
- **Two independent reviews** each wrote a judge of their own from §2, and compared 4,686 and 3,944 histories, with dates, quarter days, and the rule in every place in a contract.
  The first found that cover through the last day of a contract was called a breach, because a lapse was dated on the last day of cover.
  The second found that a cure cut off what a penalty leads to, in a form of the rule that was never published, and that a lasting duty owed for a failure ended at the first act of the party who failed. These and some smaller things are mended, each with a test.

What the rule asked of the evaluator:

- **A duty that nobody can do** (`PROVIDED FALSE`) and whose day is over fails as soon as it is entered, with no later event needed, and without the note that it was entered too late.
  The rule uses such a duty so that the consequence follows at once and counts as the consequence of a failure (`UNTIL-SPEC.md` §1).
  So does a permission that nobody can use; the rule uses one to refuse at once when it begins on the wrong day.
  Only the word `FALSE` is recognised. With another condition that is never true, such as `PROVIDED (1 EQUALS 2)`, the answer is the same, but it is given when the next event comes, as for any duty entered too late: 800 histories were run with the rule written so, and none differed.
- **Neither is listed** when a contract ends as something left unfinished or kept.
- **An `UNTIL` that stands in this library** prints no note when all under it was done before an act came. One that the author wrote still does, also inside the consequence.
- **An act of `ANY PARTY` that ends a remedy** is not the party in breach doing what the remedy asks (`UNTIL-SPEC.md` §2, rule 4).
  So a lasting duty that is itself owed for a failure goes on after the contract has ended, whoever acts.

**Left for later:** the information-level message with the rule's `@ends-because` reason is shown to whoever imports the library, as the ruling on that mark asks of every use.
