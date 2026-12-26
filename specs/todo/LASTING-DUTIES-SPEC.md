# Duties about what goes on: must be so, from one day to another

**Status: the way is ruled, the details are assumed, all is tried and nothing is built.**
§1 gives the rulings, and §2 says of each rule whether it is ruled.
It rests on `UNTIL-SPEC.md`: the rule below is written with `UNTIL ANY PARTY`, which the language does not have yet.
What is said here to come out was printed by a trial build that is not to be merged, 26 December 2026, unless a line says otherwise.
This page owns the subject: a later ruling on it is recorded here.
It answers the rest of issue #1201, with `UNTIL-SPEC.md`.
Its snippets write `THE INSTANT`, as the trial build printed it: that noun was renamed `THE TIME OF THE ACTION` on 2026-12-26 (`NORM-LOG-SPEC.md`).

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
   An act can also put a state in order up to a day, as an insurance policy does. Then that day ends it, and nobody has to say so. The breach is dated on that day, the last on which it could have been renewed, as every missed deadline is in L4; time to put it right counts from there too.
2. **It is followed from the start of the contract**, so a clause that begins on day 10 knows that the works began on day 5.
3. **What is wrong when the first day comes falls due that day**, like any deadline: it can be put right to the end of it.
4. **From the first day on, the act that puts it out of order is the breach**, at once, as with any ban, also when it is mended the same day. (Ruled.) Cancelling later on the same day does not undo it either, and a penalty stays owed when the contract is ended.
5. **Acts of one date count in the order written**, as everywhere in L4. Days are whole numbers here; on a trace with hours, "the first day" and "the last day" are moments: a break at 20.5 is outside a period that ends on 20.
6. **The last day is inside**, and the period can also end at an act (`UNTIL`).
7. **The person named answers for it, whosever act it was.** (Ruled.) CSL's duties work so: a party is "responsible that (but need not be in charge of)" an act (thesis, p. 41).
8. **The drafter says whether it is over after a breach.** `once`: that is the end of the duty, as with a ban. `each time`: it goes on, and the next break counts again, as an Act usually means.
   Two penalties open at the same time are both met by one payment, unless the act says which it is for. That is so for any two duties in L4.
9. **Time to put it right is part of the clause.** "If it falls below 100, bring it back within 5 days": the duty goes on after each cure, to the end of its period.
   Two things follow, and a drafter who minds has to say so: each cure starts the time again, so works that stop and restart every two days are never a breach under "2 days"; and time given on the last day but one runs on past the end.

| period: days 10 to 20                             | what happens                                                  |                                               |
| ------------------------------------------------- | ------------------------------------------------------------- | --------------------------------------------- |
| no works                                          | started 5, never stopped                                      | breach, day 10, seen from day 11 on           |
|                                                   | started 5, stopped 10                                         | none                                          |
|                                                   | started 10, stopped 10                                        | breach, day 10                                |
|                                                   | started 12, stopped 12, the same on 13                        | breach, day 12                                |
|                                                   | started 5, an invoice on 7                                    | breach, day 10                                |
|                                                   | started by the owner on 14                                    | breach, day 14: the contractor answers for it |
|                                                   | started 12, the owner cancels later on 12                     | breach, day 12                                |
| works must be under way                           | nothing                                                       | breach, day 10                                |
|                                                   | started 4, stopped 15                                         | breach, day 15                                |
|                                                   | started 2, stopped 5, started 9                               | none                                          |
| no works, 2 days to put it right                  | 12 to 14, and 16 to 17                                        | none                                          |
|                                                   | 12 to 14, and from 16 on                                      | breach, day 18                                |
|                                                   | from 19 on                                                    | breach, day 21                                |
| no works, or a penalty within 5 days, `each time` | started 12, penalty paid 12                                   | none                                          |
|                                                   | started 12, not paid                                          | breach, day 17: penalty unpaid                |
|                                                   | started 12, penalty paid 12, stopped 13, started 15, not paid | breach, day 20: the second penalty            |

All of these were run.
The rule was also compared with the same meaning written as a program, on 3,400 random histories with two parties, unrelated acts, late starts, acts that break and mend at once, a breach or a penalty in one or two steps, and an ending of the whole contract.
1,198 had a breach, and no date differed.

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
The encoder's line is:

```
quiet MEANS kept Contractor `starts them` `quiet after` (`in order on` 0 `for good`) 10 20 once
              (BREACH BY Contractor BECAUSE "works in the exams")
```

- `starts them` and `quiet after` are the encoder's own questions about an act: does it break the state, and for how long does it put it in order (not at all, for good, or up to a day)?
- `` `in order on` 0 `for good` `` says how the state stands when the rule begins, and on which day. For "must keep a register" it is `` `out of order on` 0 ``.
- 10 and 20 are the period, and the last input is whatever is to follow, a penalty as well as a breach.

Until `UNTIL` ships, the rule can be written by hand for one person's acts, in today's language.
That is easy to get wrong with no warning: three drafts made for this page were wrong, one of them answering `FULFILLED` for works that stopped on day 7 and started again on day 8.

**What the library rule does not give:**

- **The past.** It sees only what happens after it starts. That no longer passes in silence: in a `HENCE` that begins on day 8, a rule that says "in order on 0" refuses to answer, and says why.
  The drafter then writes how things stood on that day, or asks the record, if a clause beside the contract has been writing it down.
  A drafter who writes the wrong state still gets a wrong answer, but it is there to be read.
- **One state for two clauses.** Each clause follows its own copy.
- **A number**, such as a balance, is handed on from step to step, and that is easy to get wrong: in an account that must hold 100, with five days to bring it back, a payment of 1 starts the five days again, and nothing says so.
- **Several of a kind.** Two crews start and one stops: are works going on? The rule says no.
- **How it prints.** An undisturbed duty is printed as the machinery that watches it, `(PARTY Company MAY act PROVIDED FALSE …) UNTIL …`, and nobody can read there that the register is in order.
  Each change of state also leaves a note, "The contract was ended at 5", although only the rule's own watch was ended.
  `UNTIL-SPEC.md` §8 asks for an answer that can be read while a part is running, and this rule is its hardest case.

## 5. Three texts

The texts are Singapore Acts, read in the consolidations of the Commons repository (<https://github.com/legalese/commons>); the encodings are cut down to the lasting duty.

### 5.1 A bank's capital

Banking Act 1970, s 9(3A) and (4): a bank "must at all times maintain" capital funds of at least a stated amount, and one that fails "must immediately notify the Authority".
It stands in for a loan covenant that has to be kept. Not every ratio is one: a published credit agreement asks for its leverage ratio only when a subsidiary is designated, which is a test at an act, an ordinary condition. An encoder has to see the difference.

```
kept Bank `too little` enough (`in order on` 0 `for good`) 0 `no end` `each time`
  ((BREACH BY Bank BECAUSE "capital below the minimum")
   RAND (PARTY Bank MUST `notify the Authority` WITHIN 0 LEST …))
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

| what happens                                           | answer                                                     |
| ------------------------------------------------------ | ---------------------------------------------------------- |
| a policy to day 365, never renewed, and nobody says so | breach, day 365, the last day on which it could be renewed |
| renewed on 360 to day 730, never again                 | breach, day 730                                            |
| cancelled on 100, a new one on 110                     | breach, day 100                                            |
| two policies, to 365 and to 400; one cancelled on 50   | **breach, day 50, which is wrong**                         |

- **A state that ends by itself** is the first two rows. No act says that a policy has run out, and a rule that waits for one is silent.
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

## 9. The rule

As it runs on the trial build; the names in it are not ruled.

```
IMPORT prelude

-- A state that has to be in order from the day `opens` to the day `ends`, both inside.
--
-- `breaks` and `mends` say which acts put it out of order and back, whoever does them; `who` answers for it.
-- An act that mends has to say for how long, because no act may ever say that it is over.
-- What is wrong when the first day begins has until the end of that day.
-- From the first day on, the act that breaks it leads to `otherwise`, as does a last day that passes with nothing new.
-- `otherwise` counts as the consequence of a failure: it stays owed when the contract round the rule is ended.
-- An act that breaks and mends at once, such as changing one policy for another, leaves the state in order for as long as it says.

DECLARE `For how long` IS ONE OF
    `not at all`
    `for good`
    `up to` HAS day IS A NUMBER

-- How the state stands when the rule begins, and on which day that is true.
-- It has to be written, and the rule refuses when it begins on another day than the one written.
DECLARE Start IS ONE OF
    `in order on`     HAS `the day` IS A NUMBER, long IS A `For how long`
    `out of order on` HAS `that day` IS A NUMBER

-- `once`: a break is the end of the duty, as with a ban. `each time`: the duty goes on, and the next break counts again.
-- `days to mend`: `otherwise` follows only when it is not put right in that time, and the duty goes on.
DECLARE `After a break` IS ONE OF
    once
    `each time`
    `days to mend` HAS days IS A NUMBER

`no end` MEANS 1000000000

GIVEN long IS A `For how long`
GIVETH A NUMBER
`last day` MEANS
  CONSIDER long
  WHEN `not at all` THEN 0 MINUS `no end`
  WHEN `for good` THEN `no end`
  WHEN `up to` d THEN d

GIVEN x IS A NUMBER
      y IS A NUMBER
GIVETH A NUMBER
`the later` MEANS IF x GREATER THAN y THEN x ELSE y

GIVEN p         IS A TYPE
      a         IS A TYPE
      who       IS A p
      breaks    IS A FUNCTION FROM a TO BOOLEAN
      mends     IS A FUNCTION FROM a TO `For how long`
      start     IS A Start
      opens     IS A NUMBER
      ends      IS A NUMBER
      then      IS AN `After a break`
      otherwise IS A DEONTIC p a
GIVETH A DEONTIC p a
kept MEANS
  CONSIDER start
  WHEN `in order on` d long THEN
    (`begins on` who d
     RAND BRANCH
            IF d GREATER THAN ends THEN FULFILLED
            IF `last day` long LESS THAN d THEN `out of order` who breaks mends opens ends then otherwise (`the later` d (`due by` d opens then))
            OTHERWISE `in order until` who breaks mends opens ends then otherwise (`last day` long))
  WHEN `out of order on` d THEN
    (`begins on` who d
     RAND IF d GREATER THAN ends THEN FULFILLED ELSE `out of order` who breaks mends opens ends then otherwise (`the later` d (`due by` d opens then)))

GIVEN p   IS A TYPE
      a   IS A TYPE
      who IS A p
      d   IS A NUMBER
GIVETH A DEONTIC p a
`begins on` MEANS
  PARTY who MAY act PROVIDED FALSE WITHIN 0      -- nobody can do this; it only shows on which day the rule began
    LEST IF THE ARMING EQUALS d
         THEN FULFILLED
         ELSE REFUSE "the rule on a lasting state began on another day than the one its start was written for: say how the state stood when the rule began, or start the rule with the contract"

GIVEN then IS AN `After a break`
GIVETH A BOOLEAN
`gives time` MEANS
  CONSIDER then
  WHEN `days to mend` n THEN TRUE
  OTHERWISE FALSE

-- when a state that went out of order on `day` has to be put right, if there is any time for it
GIVEN day   IS A NUMBER
      opens IS A NUMBER
      then  IS AN `After a break`
GIVETH A NUMBER
`due by` MEANS
  CONSIDER then
  WHEN `days to mend` n THEN (`the later` day opens) PLUS n
  OTHERWISE opens

-- in order to the end of `last`
GIVEN p         IS A TYPE
      a         IS A TYPE
      who       IS A p
      breaks    IS A FUNCTION FROM a TO BOOLEAN
      mends     IS A FUNCTION FROM a TO `For how long`
      opens     IS A NUMBER
      ends      IS A NUMBER
      then      IS AN `After a break`
      otherwise IS A DEONTIC p a
      last      IS A NUMBER
GIVETH A DEONTIC p a
`in order until` MEANS
  UNTIL ANY PARTY DOES act PROVIDED THE INSTANT AT MOST limit AND (breaks act OR `last day` (mends act) AT LEAST THE INSTANT)
    IF last AT LEAST ends
    THEN PARTY who MAY act PROVIDED FALSE WITHIN 0 OF ends
    ELSE PARTY who MAY act PROVIDED FALSE WITHIN 0 OF limit LEST failed who breaks mends opens ends then otherwise limit
  HENCE BRANCH
          IF `last day` (mends act) AT LEAST THE JOIN
            THEN `in order until` who breaks mends opens ends then otherwise (IF breaks act THEN `last day` (mends act) ELSE `the later` last (`last day` (mends act)))
          IF THE JOIN GREATER THAN last
            THEN `out of order` who breaks mends opens ends then otherwise limit
          IF THE JOIN LESS THAN opens OR `gives time` then
            THEN `out of order` who breaks mends opens ends then otherwise (`due by` THE JOIN opens then)
          OTHERWISE failed who breaks mends opens ends then otherwise THE JOIN
  WHERE limit MEANS `the later` last (`due by` last opens then)

-- out of order, and to be put right by the end of `due`
GIVEN p         IS A TYPE
      a         IS A TYPE
      who       IS A p
      breaks    IS A FUNCTION FROM a TO BOOLEAN
      mends     IS A FUNCTION FROM a TO `For how long`
      opens     IS A NUMBER
      ends      IS A NUMBER
      then      IS AN `After a break`
      otherwise IS A DEONTIC p a
      due       IS A NUMBER
GIVETH A DEONTIC p a
`out of order` MEANS
  UNTIL ANY PARTY DOES act PROVIDED THE INSTANT AT MOST due AND `last day` (mends act) AT LEAST THE INSTANT
    PARTY who MAY act PROVIDED FALSE WITHIN 0 OF due LEST failed who breaks mends opens ends then otherwise due
  HENCE `in order until` who breaks mends opens ends then otherwise (`last day` (mends act))

-- it failed on `day`. The duty that is already late makes `otherwise` the consequence of a failure.
GIVEN p         IS A TYPE
      a         IS A TYPE
      who       IS A p
      breaks    IS A FUNCTION FROM a TO BOOLEAN
      mends     IS A FUNCTION FROM a TO `For how long`
      opens     IS A NUMBER
      ends      IS A NUMBER
      then      IS AN `After a break`
      otherwise IS A DEONTIC p a
      day       IS A NUMBER
GIVETH A DEONTIC p a
failed MEANS
  IF then EQUALS once
  THEN late
  ELSE late RAND again
  WHERE
    late MEANS PARTY who MUST act PROVIDED FALSE WITHIN 0 OF (day MINUS 1) LEST otherwise
    again MEANS
      UNTIL ANY PARTY DOES act PROVIDED `last day` (mends act) AT LEAST THE INSTANT
        PARTY who MAY act PROVIDED FALSE WITHIN 0 OF ends
      HENCE `in order until` who breaks mends opens ends then otherwise (`last day` (mends act))
```
