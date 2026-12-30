# When the Text Says Or

"If the flat is flooded, Ms Ng may end the lease within 20 days, or must repair the flat within 60 days."
L4 has a word for an _or_ between obligations, `ROR`, so this looks right:

```l4
GIVETH A DEONTIC Actor Action
`end the lease or repair, with ROR` MEANS
    (PARTY `Ms Ng` MAY `End the lease` WITHIN 20)
    ROR
    (PARTY `Ms Ng` MUST `Repair the flat` WITHIN 60
     LEST  BREACH BY `Ms Ng` BECAUSE "the flat was not repaired")

#TRACE `end the lease or repair, with ROR` AT 0 WITH
    (WAITUNTIL 61)
```

For sixty-one days nobody does anything, and the answer is `FULFILLED`: all is well, with the flat still under water.
**A permission that nobody has used by its last day is fulfilled**, because not using it wrongs nobody, and **an `ROR` is fulfilled as soon as one side is**.
So on day 20 the whole clause is settled, and the repair is never owed.
A note under the answer says what went with it: the duty of Ms Ng to repair the flat by day 60 "fell away".
L4 reads what is written, and does not guess that you meant something else.
This page shows what to write instead, and when `ROR` is right after all.

**Prerequisites:** [One Obligation](one-obligation.md) and [What Follows](what-follows.md).
[How a Contract Ends](how-a-contract-ends.md) explains `UNTIL`, which some of the recipes use.

**Complete example:** [when-the-text-says-or.l4](when-the-text-says-or.l4) holds the examples on this page and plays more stories with each; two rules of Recipe 4 are in [when-the-text-says-or-for-cause.l4](when-the-text-says-or-for-cause.l4).
If L4 stops at `UNTIL` or `EXPIRES` with a syntax error, your version does not have them yet: they are in the `unstable` prereleases since December 2026, and not yet in the VS Code extension.

---

## Two Questions to Ask First

Put the screen aside, and ask the first question of the text:

> **If nobody does anything, is somebody in breach?**

If the answer is **no**, and using either side settles the whole clause at once, an `ROR` with a permission in it is right: see Recipe 5.
If a notice ends the contract only after a time, or the contract ends by itself on a day, write an `EXPIRES`: see [How a Contract Ends](how-a-contract-ends.md), Step 4.

If the answer is **yes**, a permission must not stand beside the duty in an `ROR`.
Ask what the permission is there to do:

- It calls the duty off. Write it as a line over the duty, with `UNTIL`: Recipe 1.
- It is a second way to do the same job. Then both sides are a `MUST`: Recipe 2.
- It is there only if some fact is so. Write an `IF`: Recipe 3.
- It is there only once the duty has been missed. Write a `LEST`, or an `UNTIL` with a condition: Recipe 4.
- It only says that the duty may be done early. Leave it out, and write the duty alone: any act before its last day counts.

When both `UNTIL` and `LEST` look possible, the second question decides:

> **Does doing the duty early count?**

Under an `UNTIL`, the duty runs from the first day, so an early repair counts.
In a `LEST`, the duty begins only when the permission has run out, so an early repair is passed over.

| What the text says                                               | What to write                                       | If nobody acts                               | Recipe                                               |
| ---------------------------------------------------------------- | --------------------------------------------------- | -------------------------------------------- | ---------------------------------------------------- |
| may end the lease in 20 days, or must repair in 60               | `UNTIL` over the duty                               | breach on day 60                             | 1                                                    |
| the same, and the repair is not owed before day 20               | the duty as the `LEST` of the `MAY`                 | breach on day 60                             | 1                                                    |
| must repair the machine, or may replace it instead               | `ROR`, with `MUST` on both sides                    | breach                                       | 2                                                    |
| must sell no bread for 180 days, or must pay $20,000             | `ROR` of a `SHANT` and a `MUST`                     | no breach: the ban is kept                   | 2                                                    |
| must return the deposit, or may set it against what Alice owes   | `IF`, and an amount                                 | breach, unless Alice owes the whole of it    | 3                                                    |
| must hand back or shred the papers, but may keep some by law     | `IF` for "some"; `ROR` for the other or             | breach, except for those                     | 3                                                    |
| must pay in 30 days, or with a fee in 14 more                    | `LEST`                                              | breach on day 44                             | 4                                                    |
| Alice must pay, or her guarantor if she does not                 | `LEST`                                              | breach by the guarantor                      | [What Follows](what-follows.md) Step 4               |
| Alice or her guarantor must pay, whichever Ms Ng asks            | `ROR`, with `MUST` on both sides                    | breach by both                               | [What Follows](what-follows.md) Step 5               |
| must pay, or the other side may end the lease                    | `UNTIL … PROVIDED EVER FAILED`                      | the debt stays open, or a breach: you choose | 4                                                    |
| must insure, or the other side may, at the first one's expense   | `UNTIL` in the `LEST`, with a `HENCE`               | breach, after a last chance                  | 4                                                    |
| must bring it back or pay for it; if neither, a bill may be sent | `ROR` of two such rules                             | breach, after a last chance                  | 4                                                    |
| must take the next sailing, or may ask for the fare back         | `ROR`                                               | no breach                                    | 5                                                    |
| may confirm, change or cancel                                    | `ROR`, with `MAY` on every side                     | no breach                                    | 5                                                    |
| Alice may end it by a month's notice, or it ends on day 365      | `EXPIRES`, once for the notice and once for the day | no breach                                    | [How a Contract Ends](how-a-contract-ends.md) Step 4 |
| may pay back early, or must pay back by day 90                   | the duty alone, `WITHIN 90`                         | breach on day 90                             | none needed                                          |
| must pay, **and** the other side may visit                       | `RAND`                                              | breach                                       | 6                                                    |
| must repair, or must replace within 14 days (no day for repairs) | ask for the day                                     | never a breach                               | 7                                                    |

---

## Recipe 1: One Side Calls the Duty Off

This is the flooded flat.
Ending the lease is not a way to repair the flat: it is what makes the repair unnecessary.
So the permission becomes a line over the duty, and the duty goes under it, indented:

```l4
GIVETH A DEONTIC Actor Action
`repair, until the lease is ended` MEANS
    UNTIL PARTY `Ms Ng` DOES `End the lease` WITHIN 20
        PARTY  `Ms Ng`
        MUST   `Repair the flat`
        WITHIN 60
        LEST   BREACH BY `Ms Ng` BECAUSE "the flat was not repaired"
```

Nobody does anything:

```l4
#TRACE `repair, until the lease is ended` AT 0 WITH
    (WAITUNTIL 61)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY `Ms Ng`
    BECAUSE "the flat was not repaired"
    AT 60
```

If she ends the lease on day 10, the answer is `FULFILLED`, and a note says that the repair ended unfinished.
If she tries to end it on day 30, she is too late, and the repair is still owed.
A repair on day 10 counts.
(When L4 checks this rule, it notes that `WITHIN 20` does not end anything by itself. That is what you want here: the twenty days are the time she has to end the lease in.)

If calling the duty off puts somebody under a new one, write that as a `HENCE` in line with the `UNTIL`.
"Alice must work her last month, or the bakery may choose to pay her instead" is ``UNTIL PARTY `the bakery` DOES `Choose to pay instead` ``, with Alice's work under it and ``HENCE PARTY `the bakery` MUST …`` after it.
In a whole lease, write the line over everything that ends with it, and not over the repair alone: see [How a Contract Ends](how-a-contract-ends.md).

### If the repair is not owed until the choice is over

Some clauses give Ms Ng twenty days to make up her mind, and only then ask for a repair.
Then the duty is what follows when the permission runs out unused.
Give the permission a `LEST`: it is what follows if the time passes and she has not used it.

```l4
GIVETH A DEONTIC Actor Action
`twenty days to choose, then repair` MEANS
    PARTY  `Ms Ng`
    MAY    `End the lease`
    WITHIN 20
    LEST   PARTY  `Ms Ng`
           MUST   `Repair the flat`
           WITHIN 60 OF THE ARMING
           LEST   BREACH BY `Ms Ng` BECAUSE "the flat was not repaired"
```

`OF THE ARMING` counts the sixty days from the first day, when her permission began, and not from day 20.
If nobody acts, the breach is on day 60, as before.
The difference is the early repair.
If Ms Ng repairs the flat on day 10, her duty has not begun, so the repair is passed over, and on day 60 she is in breach, with the flat repaired.
If your clause does not mean that, write the `UNTIL`.

### If the duty falls due first

Suppose the repair is urgent, and due in 5 days instead of 60.
Ms Ng misses day 5, and ends the lease on day 10.
With `ROR` that is `FULFILLED`: ending the lease wipes out the missed repair.
With `UNTIL` it is a breach on day 5, because an ending does not undo a breach that is already there.

## Recipe 2: Two Ways to Do One Job

"Ms Ng must repair the washing machine within 14 days, or may replace it instead."

The "may" says that a new machine will do just as well.
It does not say that she may leave Alice with no machine.
So a new machine is a second way to do what she must, and **both sides are a `MUST`**:

```l4
GIVETH A DEONTIC Actor Action
`repair the machine or replace it` MEANS
    (PARTY  `Ms Ng`
     MUST   `Repair the washing machine`
     WITHIN 14
     LEST   BREACH BY `Ms Ng` BECAUSE "the machine was not repaired")
    ROR
    (PARTY  `Ms Ng`
     MUST   `Replace the washing machine`
     WITHIN 14
     LEST   BREACH BY `Ms Ng` BECAUSE "the machine was not replaced")
```

Either act, in time, gives `FULFILLED`. She never has to do both.
If she does neither:

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY `Ms Ng` BECAUSE "the machine was not repaired" AT 14
    BY `Ms Ng` BECAUSE "the machine was not replaced" AT 14
```

Had the second side been a `MAY`, that answer would be `FULFILLED`.

One of the ways can be a ban.
"The bakery must sell no bread for 180 days, or pay Ms Ng $20,000 in that time" is an `ROR` of a `SHANT` and a `MUST`.
If nobody acts, nobody is in breach, because doing nothing keeps the ban; if the bakery sells bread, it owes the $20,000 by day 180.
When nobody acts, the note under the answer says that the duty to pay fell away, and here that is just what the clause means.

## Recipe 3: It Depends on a Fact

"Ms Ng must return the $500 deposit within 14 days, or may set it against what Alice owes."

If nobody does anything, is somebody in breach?
You cannot say until you know **what Alice owes**, and the sentence uses that fact without asking for it.
So make it an input, and let an `IF` use it:

```l4
GIVEN `what Alice owes` IS A NUMBER
GIVETH A DEONTIC Actor Action
`the deposit, less what Alice owes` MEANS
    IF `what Alice owes` AT LEAST 500
    THEN FULFILLED
    ELSE PARTY  `Ms Ng`
         MUST   Pay `Ms Ng` Alice amount PROVIDED amount AT LEAST (500 MINUS `what Alice owes`)
         WITHIN 14
         LEST   BREACH BY `Ms Ng` BECAUSE "the deposit was not returned"
```

There is no `MAY` left: to set the debt against the deposit is to pay back less.
Alice owes $200, and Ms Ng pays back the other $300:

```l4
#TRACE `the deposit, less what Alice owes` 200 AT 0 WITH
    PARTY `Ms Ng` DOES Pay `Ms Ng` Alice 300 AT 5
    (WAITUNTIL 15)
```

```
Result:
  FULFILLED
```

With `0` in place of `200`, the same payment leaves Ms Ng in breach on day 14.
If she does nothing, she is in breach whether Alice owes $0 or $200, and not if Alice owes $500.
With `ROR` and a `MAY`, the answer to all of these would be `FULFILLED`.

**An exception is a fact too.**
"Ms Ng must hand back or shred Alice's papers within 10 days, but may keep any that the tax rules tell her to keep."
The "or" is Recipe 2, and the "but may" is an `IF` around it, with one more input: ``IF `the tax rules say to keep it` THEN FULFILLED ELSE …``, and after the `ELSE` the two `MUST`s, joined with `ROR`.

## Recipe 4: Only After a Failure

"Alice must pay $1,500 within 30 days, or $1,550 within 14 days after that."

The second half is for when the first has failed, so it is a `LEST`: the late fee of [What Follows](what-follows.md), Step 2.
With `ROR` the late rent would be a choice that Alice is free to make, and not a failure.
The two part company when something turns on the failure.
Take the rent both ways, once with the `LEST` and once with an `ROR` (the companion file has both), put each under an `UNTIL` as in Recipe 1, and let Ms Ng end the lease on day 35 with no rent paid.
With the `LEST`, Alice still owes the $1,550.
With the `ROR`, she owes nothing: L4 keeps what is owed because somebody failed, and lets the rest go.
If her guarantor may pay as well as she, put the fee in the `LEST` of both sides, because a breach names only those who failed last.

### Or the other side may end the contract

"Alice must pay within 30 days, or Ms Ng may end the lease."

Here the permission itself waits for the failure.
Written as an `ROR`, it lets Ms Ng end the lease on day 35 and gives `FULFILLED`: the missed rent is forgotten.
`LEST PARTY … MAY` alone is no better, because the rent is then no longer owed by anybody.
Write a line over the rent, with a condition:

```l4
GIVETH A DEONTIC Actor Action
`pay, or the lease may be ended` MEANS
    UNTIL PARTY `Ms Ng` DOES `End the lease` PROVIDED EVER FAILED (PARTY Alice MUST Pay _ _ _)
        PARTY  Alice
        MUST   (Pay Alice `Ms Ng` 1500)
        WITHIN 30
        LEST   PARTY  Alice
               MUST   (Pay Alice `Ms Ng` 1500)
```

`EVER FAILED (…)` asks whether Alice ever missed a payment, and each `_` means "whatever it was".
On day 20 nothing has been missed, so Ms Ng can end nothing.
If she ends the lease on day 35, it is over, and the rent is still owed.

**The missed rent has to lead somewhere**, and here it leads to the same duty with no last day.
That has a price: if nobody ever acts, the rent stays owed for ever, and L4 never says "breach".
With `LEST BREACH …` in its place, nobody acting is a breach on day 30.
But then the breach stays the answer: Ms Ng can end the lease on day 35, and the screen shows neither that she did nor that the rent is owed.

### Or the other side may do it instead

"Alice must insure the flat within 14 days, or Ms Ng may insure it at Alice's expense."

Once Alice is late, Ms Ng's act does two things: it calls off the duty to insure, and it puts a debt in its place.
So the `LEST` holds a Recipe 1, with a `HENCE`:

```l4
GIVETH A DEONTIC Actor Action
`insure the flat, or pay for it` MEANS
    PARTY  Alice
    MUST   `Insure the flat`
    WITHIN 14
    LEST   UNTIL PARTY `Ms Ng` DOES `Insure the flat for Alice`
               PARTY  Alice
               MUST   `Insure the flat`
               WITHIN 30
               LEST   BREACH BY Alice BECAUSE "the flat was not insured"
           HENCE  PARTY  Alice
                  MUST   (Pay Alice `Ms Ng` 300)
                  WITHIN 14
                  LEST   BREACH BY Alice BECAUSE "the insurance was not paid back"
```

The clause does not say how long Alice may stay late if Ms Ng does nothing; the 30 is a choice, and one to ask about.
If nobody acts, Alice is in breach on day 44.
If Ms Ng insures on day 20, Alice owes her the $300 by day 34, and no longer has to insure.
If Alice insures first, even late, there is nothing left to charge her for.

"If the rent is late, Ms Ng may give Alice 7 more days" has the same shape: giving more time calls the old duty off, and the `HENCE` is the same duty again, `WITHIN 7`.

### Or, if neither is done, a bill

"Alice must bring the painting back or pay for it within 14 days. If she does neither, Ms Ng may send her a bill, to be paid within 10 days."

Here two ways are missed, and not one.
Each way has the shape of the insurance: do it within 14 days, and in the `LEST` a last chance of 30 days, until Ms Ng sends the bill.
So write that rule once, with the act as an input (it is `` `this way, or a bill` `` in the companion file), and join the two ways with `ROR`:

```l4
GIVETH A DEONTIC Actor Action
`bring the painting back, or pay for it` MEANS
        `this way, or a bill` `Bring the painting back`
    ROR `this way, or a bill` `Pay for the painting`
```

If nobody acts, Alice is in breach on day 44, when the last chance is over.
If Ms Ng sends a bill on day 20, it has to be paid by day 30, and paying it settles everything.
The price is that from day 14 to day 44 the screen says what Alice still owes, and not that she is in breach.

Two other forms have another price:

- **The bill as a bare `MAY` in both `LEST`s.** If nobody acts, L4 waits for a bill for ever and never says "breach".
- **The choice as in Recipe 2, `RAND` a `MAY` with `PROVIDED EVER FAILED` for each way.** The breach is dated on day 14, as the clause says, but it stays one after the bill was paid. Take this one if the date matters more to you.

## Recipe 5: When `ROR` Is Right

"The sailing is cancelled. Alice must take the next one within 7 days, or may ask for her fare back within 14."

If Alice does nothing, has she wronged the ferry company?
No: she has let two offers go.
The "must" only says what she has to do if she wants to sail.
So the answer to the first question is no, and `ROR` with a permission says just that:

```l4
GIVETH A DEONTIC Actor Action
`the next sailing, or the fare back` MEANS
    (PARTY  Alice
     MUST   `Take the next sailing`
     WITHIN 7)
    ROR
    (PARTY  Alice
     MAY    `Ask for the fare back`
     WITHIN 14
     HENCE  PARTY  `the ferry company`
            MUST   `Pay the fare back`
            WITHIN 10
            LEST   BREACH BY `the ferry company` BECAUSE "the fare was not paid back")
```

If Alice does nothing, the answer is `FULFILLED`, and this time it is the right one.
The note under it says that her duty to take the next sailing fell away, because L4 cannot know that you meant that.
To say that you did, add `LEST FULFILLED` to the permission, in line with its `HENCE`: the answers stay the same, and the note goes.
If she asks on day 10 and is not paid, the ferry company is in breach on day 20.
If she asks, and then sails after all, sailing settles the clause, and the fare is no longer owed.

**A list of powers** is an `ROR` too.
In "the tribunal may confirm, change or cancel the new rent within 60 days", the word is `MAY` on every side, ``(PARTY `the Rent Tribunal` MAY …) ROR (…) ROR (…)``.
It does one of them, and the matter is closed; if it does none, nobody is in breach.
If it _has_ to decide, write `MUST` on every side, as in Recipe 2.

## Recipe 6: The Text Says "And"

"Alice must pay the rent within 7 days, and Ms Ng may inspect the flat within 30."

These are two clauses and not a choice, so join them with `RAND`: if nobody acts, Alice is in breach on day 7, and an inspection does not change that.
With `ROR`, an inspection would pay Alice's rent.

## Recipe 7: One Side Has No Date

"Ms Ng must repair the washing machine, or must replace it within 14 days."

The repair has no last day, so it can never be late, and an `ROR` is broken only when every side is.
After a hundred days in which nobody does anything, L4 still says that Ms Ng `MUST` repair the machine, and never that she is in breach.
Ask whoever wrote the clause for the day, and put it on both sides.
If one day is meant for the whole clause, `EXPIRES ON 14` over the `ROR` gives it to every side, and then nobody acting is a breach on day 14.

---

## What to Watch For

- **L4 warns of the plainest case only.** It warns when it checks the clause that opens this page. Today it says nothing if the permission leads on to something else in a `HENCE`, or if you use it by its name, and if nobody acts the answer is `FULFILLED` all the same. When you play the story in which nobody acts, the note under the answer covers these too: it names each duty that fell away. Nor can L4 know when doing nothing is allowed, so it also speaks of some clauses that are right. Ask the first question yourself, and always play the story in which nobody acts.
- **Taking the date off the permission does not help.** It then stays open for ever, the missed repair is forgotten, and L4 never says "breach".
- **A sum that may not exist belongs in the duty.** Say Alice must return the crates, or pay one delivery's share of $300, and there were no deliveries. In ``MUST Pay Alice `Ms Ng` (…)``, L4 works the sum out only when somebody pays. In an `IF` or a `WITHIN` it does so at once, and stops with an error even if she returns the crates. (If the sum is owed by itself, and not in an "or", an `IF` on the number of deliveries comes first, as in Recipe 3: no deliveries, nothing owed.)
- **`l4 explore`**, which tries every path through a contract, does not follow one with an `UNTIL` or an `EXPIRES` in it yet, and `l4 export bpmn` cannot draw one.

---

## Now You Try

> 1. "Alice must paint the wall within 30 days, or may pay Ms Ng $200 instead."
> 2. "Alice must return the spare key by day 5, or pay $50 within 10 days after that."
> 3. "Alice may take the parking space or the bicycle rack, within 10 days."

For each one, say whether somebody is in breach if nobody acts, and which recipe it is.
Then write the first, and play the story in which nobody acts.

<details>
<summary>Solution</summary>

The first is a breach, and Recipe 2: two ways to put the wall right.
The second is a breach, and Recipe 4: the $50 is for when the key is late.
The third is no breach, and Recipe 5: two permissions.

The companion file has the first, under the name `` `paint the wall, or pay for it` ``.
With nobody acting, Alice is in breach on day 30, and the screen names both sides.

</details>

---

## What You Learned

- **Ask first: if nobody does anything, is somebody in breach?** Then play that story and see whether L4 agrees.
- **A permission that nobody has used by its last day is fulfilled**, unless its `LEST` says what follows, and one fulfilled side settles an `ROR`. So `ROR` with a permission is right only when doing nothing is allowed.
- **A permission that calls a duty off is an `UNTIL`** over the duty. **A second way to do the job is a `MUST`** on both sides of an `ROR`.
- **What depends on a fact is an `IF`. What comes after a failure is a `LEST`.**
- **Under an `UNTIL`, doing the duty early counts; in a `LEST` it does not.**

---

## Next Steps

- [Keeping Something So](keeping-something-so.md) — duties about how things stand, and not about one act
- [Several Parties](several-parties.md) — `RAND`, all of these, and `ROR`, any of these, among three flatmates
- [`UNTIL` and `EXPIRES`](../../reference/regulative/UNTIL.md) — every form of the ending line
- [`RAND` and `ROR`](../../reference/regulative/consequences.md#rand-and-ror) — when each is fulfilled, when it is breached, and whom the breach names
- [A contract that is left by an ROR](../../reference/errors/README.md#lint-exit-by-ror) — the warning, and the two forms it suggests
