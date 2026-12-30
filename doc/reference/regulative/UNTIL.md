# UNTIL and EXPIRES

`UNTIL` and `EXPIRES` end a contract, or a part of one, while it is still running: when somebody acts, on a day, or on a day that a notice names.

Think of a shop that announces its closing day.
Until then it trades as usual; at the end of that day it shuts; and its bills are still to be paid.
In L4 the last part is true only of what the shop owes for an earlier failure.
A price that was earned is a bill you have to write beside the part that ends: see [What goes on after the end](#what-goes-on-after-the-end).

## Syntax

```text
UNTIL PARTY party DOES act          -- the ending line; or ANY PARTY
  the part that ends                -- everything under the heading
HENCE what follows the ending       -- optional

EXPIRES ON day                      -- the last day; or EXPIRES AFTER length
  the part that ends
HENCE what follows the ending

EXPIRES ON day                      -- an ending on notice
  WHEN PARTY party DOES notice day PROVIDED condition
  UNLESS PARTY party DOES withdrawal day WITHIN length
    the part that ends
HENCE what follows the ending
```

An ending line stands over the part that it ends, and the part is indented under it.
An ending line is one line, and so is each `WHEN` and `UNLESS` under it: give a long condition or a long day a name.
A `HENCE` in line with the ending line says what follows the ending; one in the part belongs to a rule there, and starts no further left than the part does.
To write something beside the part, joined with `RAND`, put brackets round the ending line and all that belongs to it.
Until the ending, the part runs as it would without the line.

**Example file:** [until-example.l4](until-example.l4)
**Tutorials:** [How a Contract Ends](../../tutorials/obligations/how-a-contract-ends.md), and [When the Text Says Or](../../tutorials/obligations/when-the-text-says-or.md) for a clause such as "may terminate, or must repair"

## Ending by an act

```l4
GIVETH A DEONTIC Party Act
`the services` MEANS
  PARTY Provider MUST `do the work` WITHIN 30
    HENCE `the services`
    LEST PARTY Provider MUST pay WITHIN 14
           LEST BREACH BY Provider BECAUSE "damages not paid"

GIVETH A DEONTIC Party Act
`the agreement` MEANS
  UNTIL PARTY Customer DOES terminate
    `the services`
  HENCE PARTY Provider MUST `return the deposit` WITHIN 10
          LEST BREACH BY Provider BECAUSE "deposit not returned"
```

The provider works every 30 days until the customer terminates, and then returns the deposit.

- `OR` joins several acts that end the same part: `UNTIL PARTY Customer DOES terminate OR PARTY Provider DOES terminate`. `UNTIL ANY PARTY DOES terminate` does not mind who acts.
- `PROVIDED` says on what condition the act ends the part.
- `AFTER`, `WITHIN` or `BEFORE` says when the act may be used to end it. It does not end the part when that time is over; for that, use `EXPIRES`.
- The ending line is a power. It says that the act ends the part, not that the party was allowed to do it. If ending the contract early is a breach, say so in a rule beside the part, which sees the act too.
- The act that ends the part is not seen by anything in the part.
- A permission to end the contract is not one side of an `ROR`. `(PARTY Customer MAY terminate WITHIN 20) ROR (PARTY Provider MUST deliver WITHIN 60)` is fulfilled on day 20 if nobody acts, and the delivery is never owed. Under `UNTIL PARTY Customer DOES terminate WITHIN 20`, it is owed until the customer terminates. See [`RAND` and `ROR`](consequences.md#rand-and-ror).

A ban can carry the line itself, as the only kind of rule that can: `PARTY Tenant SHANT sublet UNTIL PARTY Landlord DOES consent`.

### Ending for cause

Many contracts can be ended only once the other side has failed.
The condition of the ending line can ask [what became of a duty](norm-log-read.md):

```l4
GIVETH A DEONTIC Party Act
`terminable for cause` MEANS
  UNTIL PARTY Customer DOES terminate PROVIDED EVER FAILED (PARTY Provider MUST deliver)
    `the delivery`
  HENCE PARTY Provider MUST `return the deposit` WITHIN 10
          LEST BREACH BY Provider BECAUSE "deposit not returned"
```

The delivery is due on day 30.
If the customer terminates on day 32, the contract ends, and the damages for the late delivery stay owed.
On day 30 itself, or before it, nothing has failed yet, so the same act ends nothing.

- Give the duty a `LEST`, which says what is owed for the failure. Without one the failure is a breach, and ending the contract does not undo a breach.
- `EVER FAILED` counts a failure that was made good later. `UNCURED` counts only one that was not.
- **In a contract that repeats, `UNCURED` stays true after the failure was made good.** With "pay within 30 days, or with a fee within 14 more, and then the next month", the late payment leads on to the next month, and the failure counts as made good only when all that it leads to is done. Ask instead whether what the failure left owing is still open: ``OUTSTANDING (PARTY Tenant MUST `pay rent` UNDER LEST)``. `UNDER LEST` picks out a duty that is there because of an earlier failure.
  What follows the ending line itself is not one of these: it is armed by a `HENCE`, also when the part ended on its last day, so `UNDER HENCE` finds it (decided by Claude 2026-12-28, pending Meng's review).
- `OUTSTANDING` says yes of a duty whose day has not come, also when something else in the contract is already breached. Asked in another place, the question is then [refused or answered no](norm-log-read.md). So with an inspection missed on day 20 and a delivery due on day 30, a customer who may terminate while the delivery is outstanding can do so on day 25, and what follows the ending starts.
- The question is asked before the part has seen the act.
- A contract that asks it has to be run in one go: a run that goes on from an earlier one stops at the question and says so.
- It also stops, and says so, if an `ROR` in the part could read an input that nobody supplied.

**Example file:** [until-for-cause-example.l4](until-for-cause-example.l4)

## What is kept, and what is dropped

When a part ends, what is still pending in it is sorted by one question: is it there because somebody failed?

| pending in the part                                                   | when the part ends |
| --------------------------------------------------------------------- | ------------------ |
| a duty, a ban or a permission of the contract itself                  | dropped            |
| what an earlier failure left owing: anything a `LEST` led to          | kept               |
| what comes after the party who failed has done what the `LEST` asked  | dropped            |
| a breach                                                              | stands             |
| a duty that falls due on the very day of the act, and is not yet done | dropped            |

An ending on a day is different in the last row: see [below](#ending-on-a-day).

What a `LEST` asks can have an ending line of its own, as in "repair it, until the buyer calls it off".
An act on such a line is the party who failed doing what was asked only if the line names that party, and what follows it is then dropped.
`ANY PARTY` asks nobody, so what follows `UNTIL ANY PARTY DOES …` is kept, also when the party who failed acts.

**Start the next round in the right place.**
In a contract that repeats, write the next round in the `HENCE` of what the `LEST` asks: "pay late, with a fee, and then the next month".
If the `LEST` itself starts the next round, as in `LEST (… RAND the same rule)` or `LEST the same rule`, the next round is there because of a failure, so it is kept, and falls due after the contract has ended.
Once it is met, no further round starts; if it is missed too, the one after it is kept in the same way.
`l4 check` [warns of it](../errors/README.md#lint-ending-keeps-the-next-round).

**A breach stays the answer, even if the contract is ended after it.**
The ending still drops what is pending, and what follows it still runs beside the breach, but the answer shows the breach, and not what is owed after the ending.
A power that asks whether the debt is `OUTSTANDING` can no longer be used, because a duty that was breached is not open any more.
If a debt is to stay open, so that the other side can end the contract over it and the answer shows what is owed, let the last `LEST` lead to a duty with no `WITHIN`, and not to a `BREACH`.

So damages for late work are still owed after the customer terminates, and a repair that is done after the end does not bring the contract back.
If somebody has a right to claim for the failure, what they claim is owed too, whether they claim before the ending or after it.

The answer carries a note that says which duties ended unfinished and what is kept, by whom and by when.
A permission or a ban that is dropped is not named.
Ruled 29 December 2026, not built: the note names a ban or a permission that ended, as it names a duty (UNTIL-SPEC §1.8, condition 3).
A repair that is done after the end leads to nothing more, and a note names what would have come next.

What follows the ending does not run if all that was in the part had been done before the act came: there was nothing left to end.
A note says so.
But a part with a last day that something follows goes on to that day, even when all in it is done, so an act that comes before the day still ends it.

## What goes on after the end

**A price for work that was done is not kept.**
It is there because somebody performed, and not because somebody failed.
Write it beside the part, joined with `RAND`:

```l4
GIVETH A DEONTIC Party Act
`pay for the work` MEANS
  PARTY Provider MAY `do the work` WITHIN 30
    HENCE PARTY Customer MUST pay WITHIN 30
            LEST BREACH BY Customer BECAUSE "price not paid"

GIVETH A DEONTIC Party Act
`the job` MEANS
  (UNTIL PARTY Customer DOES terminate
     PARTY Provider MUST `do the work` WITHIN 30)
  RAND `pay for the work`
```

The clause beside the part has the time limit of the work.
Without one it would still wait when the part has ended, and work done then would have to be paid for.
If the work comes in rounds, give the clause a name and start it again after its `HENCE`: `HENCE (… RAND that name)`.

When a file is checked, L4 warns of a price, or of any other duty that comes after somebody else's performance, that an ending would drop, and shows the clause to write.
A duty of confidence, a warranty, or anything else that is to outlast the part is written beside it in the same way.
This warning is not given for a ban, such as a duty of confidence (a ban that ends with the term is named separately, as information, when the file is checked, unless it is written again after the term), for a duty that comes after the same party's own performance, such as a seller's warranty after the seller has delivered, or for one that comes after an act that was only permitted, with `MAY`.

## Several endings

Each ending line can have a `HENCE` of its own, on its line.
A `HENCE` under the part belongs to the ending line, if there is only one.

```l4
GIVETH A DEONTIC Party Act
`a year of services` MEANS
  UNTIL PARTY Customer DOES terminate HENCE (PARTY Customer MUST `pay a termination fee` WITHIN 30)
  UNTIL PARTY Provider DOES terminate HENCE (PARTY Provider MUST `return the deposit` WITHIN 10)
  EXPIRES AFTER 365
    `the services`
```

The first ending that comes ends the part, and only what follows that one runs.

## Ending on a day

The part under `EXPIRES` is the **term**, and the last day belongs to it.
The last day is the deadline of whatever has none.
When it is over, the term ends as if it were cancelled then.

- `EXPIRES ON day` takes a DATE, or a NUMBER on a [clock that counts](dated-traces.md). L4's service counts seconds and refuses a DATE here. `EXPIRES AFTER length` counts from the start of the part, or, with a `WHEN`, from the notice.
- The last day counts: an act on it is in time.
- A duty due on or before the last day lapses if it is not done. A duty with no date is due on the last day.
- A duty due after the last day is dropped, with a note.
- A duty with no date in an `ROR` is a breach only if no other side is left.
  With a side dated after the last day, the duty with no date is not broken on the last day, because that side was still open.
  In "hand back the keys, or pay by next month", under a last day in the first week, not handing back the keys is no breach on the last day: paying was still open.
  The result says so.
  L4 warns of this when the file is checked, because a side dated after the last day can be meant in two ways: either the date was meant to fall inside the term, or the duty survives the term and is to be written after it or beside it (see [Beside the term, or after it](#beside-the-term-or-after-it)).
  The [norm log](norm-log-read.md) does not yet say so in every shape: it can list such a duty as failed where it should say dropped (legalese/l4-ide#1481).
  When such a duty has a remedy of its own (`LEST`), the build lets it fail to the remedy, and the remedy runs; whether it should is open (UNTIL-SPEC §1.7), except where the ruling on the next line reaches it.
  Ruled 29 December 2026, not built: where another side of the `ROR` is let go, a late fee for a side that failed goes with the `ROR`, and the note says that it was dropped, and why (UNTIL-SPEC §1.8, condition 5).
  Beside a side that is due on the last day, or beside another duty with no date, the build fails the duty on the last day, and the `ROR` is a breach.
  Beside a side that is itself a `RAND`, an `EVERY` group or an `ROR`, its answer is in UNTIL-SPEC §1.7, Q4.
  Whether either is right is not decided (UNTIL-SPEC §1.7, Q2 to Q4).
- Ruled 29 December 2026, not built: a last day on a whole `ROR` is the same last day on each side, and so is an act or a notice that ends the contract early, so each side ends separately.
  The ending's own `HENCE` goes once, not onto each side (UNTIL-SPEC §1.8, condition 5).
- Each side of a `RAND` goes by these rules on its own.
  With a rent due on day 7 and a repair due on day 200, under a last day of 100, a missed rent is a breach on day 7 and stays one; if the rent is paid, the repair is dropped on day 100, with a note, and the answer is `FULFILLED`.
  A `RAND` that is one side of an `ROR` can lose a remedy: see "A remedy for an earlier failure" below.
- A failure on the last day itself counts as an earlier failure, and what follows from it is kept.
  Whether it should is open (UNTIL-SPEC §1.7, Q1).
- What follows from an earlier failure and has no date of its own stays owed with no end.
  Whether the last day should be its deadline, so that it is a breach if not done by then, is open (UNTIL-SPEC §1.7, Q12).
- A remedy for an earlier failure is kept after the end.
  The build loses one that a member of a `RAND` owes when another member of the `RAND` has no date or fails on the last day, in an `ROR` that has a side left: the term then ends `FULFILLED`, where the remedy, not done, should make it a breach (legalese/l4-ide#1509).
  Where the other member failed before the last day, the build drops the remedy with the lost `RAND`, as the page on [`RAND` and `ROR`](consequences.md#rand-and-ror) says; whether it should be kept instead is open (UNTIL-SPEC §1.7, Q13).
- If the last day was over before the part begins, nothing in it is owed and nothing follows.
- If something follows the last day, it runs then, even if all in the part has been done before.

## Ending on notice

```l4
GIVETH A DEONTIC Party Act
`services on notice` MEANS
  EXPIRES ON end
    WHEN PARTY Customer DOES `give notice` end PROVIDED end AT LEAST (THE TIME OF THE ACTION PLUS 45)
    UNLESS PARTY Customer DOES `withdraw the notice` end WITHIN 5
      `the services`
  HENCE PARTY Provider MUST `cut off access` WITHIN 1
```

The 45 days are those of a real clause.
In a transition services agreement between Modine and Platinum SpinCo (1 October 2026, section 5.02), the recipient may end a service "upon the giving of at least forty-five (45) days' prior written notice".

The notice names the last day, and from then on the rules above apply to it.
Until then, in the notice period, the contract goes on as it was: the services are still owed.

- The name in the notice, `end` here, can be used in the last day, the conditions, the withdrawal and what follows.
- Where the notice names no day, count from it: `EXPIRES ON (THE JOIN PLUS 45) WHEN PARTY Customer DOES terminate`.
- With `UNLESS`, the notice can be withdrawn. `WITHIN` counts from the notice.
- Several notices can be given. The earliest last day that has not been withdrawn ends the part, and a later one does not put it off. A notice given while an earlier one stands counts even when all in the part has been done, if something follows the earlier notice's last day. That is how the build reads it, and the specification leaves it open (UNTIL-SPEC §1.7). No note says which day stands.
- A notice that names a day already past, or that does not meet its condition, ends nothing, and a note says so.
- What the notice itself sets off, such as a handover plan, is a permission of its own, in the part: ``PARTY Customer MAY `give notice` end HENCE …``.

## Beside the term, or after it

A last day belongs to a term, the part under `EXPIRES`, and never to "the agreement".
An agreement can have two phases: the term, and what survives it.
What survives the term is written in one of two places: beside the term, joined with `RAND`, or after it, in its `HENCE`.
A tail that is dated from the end, such as twelve months of non-solicitation or six years of secrecy, has a last day of its own.

An NDA is the plainest example.
Its term is a year in which the Discloser may share secrets.
Secrecy, and the duty to return or destroy the papers when the Discloser asks, outlive the term, and so does a promise not to hire away the Discloser's workers for 100 days from the end of the term.

```l4
-- The term: for a year, the Discloser may share secrets.
-- What is set off by the end itself goes after the term, in its HENCE.
-- It is dated from the end, so it has a last day of its own: 100 days after the term.
GIVETH A DEONTIC Party Act
`the term` MEANS
  EXPIRES ON 365
    PARTY Discloser MAY `share a secret`
  HENCE PARTY Recipient SHANT `hire away a worker` WITHIN 100

-- Secrecy outlives the term, so it stands beside it.
GIVETH A DEONTIC Party Act
secrecy MEANS
  PARTY Recipient SHANT `tell an outsider`

-- The request can come inside the term, so return or destroy stands beside it.
GIVETH A DEONTIC Party Act
`on request` MEANS
  PARTY Discloser MAY `request the papers`
    HENCE (PARTY Recipient MUST `return the papers` WITHIN 10)
          ROR (PARTY Recipient MUST `destroy the papers` WITHIN 10)

GIVETH A DEONTIC Party Act
`the NDA` MEANS
  `the term` RAND secrecy RAND `on request`
```

**Example file:** [until-nda-example.l4](until-nda-example.l4)

Run with `l4 run`, it answers:

| what happens                                                                   | answer                                                                              |
| ------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------- |
| The Discloser asks for the papers on day 100, and nothing is done              | A breach by the Recipient: the return and the destruction were both due by day 110. |
| The Discloser asks on day 100, and the Recipient returns the papers on day 105 | Nothing is breached. What stands is the ban on telling an outsider.                 |
| The Discloser asks on day 400, after the term, and nothing is done             | A breach, due by day 410: the clause beside the term goes on after it.              |
| The Recipient tells an outsider on day 500                                     | A breach on day 500: secrecy outlived the term.                                     |
| The Recipient hires away a worker on day 400, 35 days after the term           | A breach on day 400.                                                                |
| The Recipient hires away a worker on day 500, 135 days after the term          | Nothing is breached: the promise ran through day 465, a last day of its own.        |

**Where a survivor goes.**

- **Beside the term**, where the request that sets the clause off can come inside the term.
  Here the Discloser can ask for the papers at any time, so `` `on request` `` stands beside the term.
- **After the term, in its `HENCE`**, where the request can come only at or after the end, or where the end itself sets the clause off.
  The promise not to hire away a worker is set off by the end, and is dated from it.
  A customer's right, on expiry, to ask for its data back is a request that can come only after the end.
  Written beside the term, the same clause would take a request made before the end too.
  Written after it, the clause does not see a request made earlier:

```l4
-- Written in the HENCE of the term, the clause is armed only when the term ends.
GIVETH A DEONTIC Party Act
`the NDA with the request after` MEANS
  EXPIRES ON 365
    PARTY Discloser MAY `share a secret`
  HENCE `on request`
```

A request on day 100 finds nothing armed, and the answer is still the permission waiting for a request.
A request on day 400 is a breach, due by day 410.

- **After needs something to start from.**
  The `HENCE` of a term with a fixed last day, as here, runs on that day, unless the last day was over before the term began.
  The `HENCE` of a part that an act ends does not run if all that was in the part had been done before the act came: see [What is kept, and what is dropped](#what-is-kept-and-what-is-dropped).
  So a clause that must come after such a part needs a duty still pending in it, or a fixed last day as well as the act.
- **An `or` of duties with no date inside the term** is due on the last day: if neither side is done by then, it is a breach on that day.

## An ending inside an ending

A part can have an ending inside a part that has one.
If the outer one comes before what follows the inner one is done, that is dropped with the rest, unless it is owed for a failure.

Here a lease ends on day 90, and the deposit is then due within 30 days:

```l4
GIVETH A DEONTIC Party Act
`lease in a larger agreement` MEANS
  UNTIL PARTY Customer DOES terminate
    EXPIRES ON 90
      PARTY Customer SHANT sublet
    HENCE PARTY Provider MUST `return the deposit` WITHIN 30
            LEST BREACH BY Provider BECAUSE "deposit not returned"
```

If the term of the larger agreement is ended on day 100, the deposit is dropped, and a note names it.
L4 warns of this when the file is checked, and shows the clause that keeps it, to write beside the term of the larger agreement:

```l4
GIVETH A DEONTIC Party Act
`lease with the deposit beside` MEANS
  (UNTIL PARTY Customer DOES terminate
     EXPIRES ON 90
       PARTY Customer SHANT sublet)
  RAND (EXPIRES ON 90
          FULFILLED
        HENCE PARTY Provider MUST `return the deposit` WITHIN 30
                LEST BREACH BY Provider BECAUSE "deposit not returned")
```

Now the deposit is due by day 120 whether or not the term of the larger agreement has ended.

## A duty that something is so

"The employer shall maintain insurance" is not ended by an act: it is broken by one, or by a day on which nothing was renewed.
The library [lasting](../libraries/lasting.md) has a rule for it, written with `UNTIL ANY PARTY`.

## What this does not do yet

- A notice cannot put the last day off. A term that can be extended by notice has to be written another way.
- **A notice may count although all was done before it.** That can happen when a notice is given while an earlier notice stands and something follows the earlier notice's last day, and where an `ROR` in the part reads an input that nobody supplied: L4 then runs its sides one after the other, and has not looked at the second side when the notice comes. The run adds a note, "is taken to count, and that may be wrong". Supply the input to be sure.
- [`l4 explore`](explore.md) does not follow a contract with an ending in it, and says so. [`l4 lts`](lts-list.md) lists what is owed at the end of a trace, the ending lines and the last day included. It does not read a file that asks [what became of a duty](norm-log-read.md), and says so.
- `l4 export bpmn` refuses a contract with an ending in it.
