# How a Contract Ends

A lease ends on its last day, when the tenant hands back the keys, after a month's notice, or because the rent did not come.
This page writes each of those, and then asks what is still owed when it is over.

**Prerequisites:** [One Obligation](one-obligation.md) and [What Follows](what-follows.md).
This page assumes you can read a `HENCE`, a `LEST` and the "still owed" line.

**Complete examples:** [how-a-contract-ends.l4](how-a-contract-ends.l4), and [how-a-contract-ends-for-cause.l4](how-a-contract-ends-for-cause.l4) for Step 5.
If L4 stops at `UNTIL` or `EXPIRES` with a syntax error, your version does not have them yet: they are in the `unstable` prereleases since December 2026, and not yet in the VS Code extension.

---

## What You'll Build

The same tenancy: Ms Ng lets a flat to Alice, for $1,500 every thirty days.
Alice has paid a deposit of $500.
The lease says five things about its end:

- **It runs for a hundred days.**
- **Alice may leave earlier, by handing back the keys.**
- **Or she gives a month's notice, and names the day.**
- **If a rent is late, Ms Ng may end the lease.**
- **When it is over, Ms Ng returns the deposit within fourteen days.**

As always, the file begins with who can act and what can be done:

```l4
DECLARE Actor IS ONE OF Alice, `Ms Ng`

DECLARE Action IS ONE OF
    Pay                  HAS payer  IS AN Actor
                             payee  IS AN Actor
                             amount IS A NUMBER
    `Hand back the keys` HAS tenant IS AN Actor
    `Give notice`        HAS giver      IS AN Actor
                             `last day` IS A NUMBER
    Receipt              HAS issuer IS AN Actor
                             to     IS AN Actor
                             amount IS A NUMBER
```

---

## Step 1: A Lease That Never Ends

Here is the rent.
Each payment is followed by the next one, because the `HENCE` names the rule itself:

```l4
GIVETH A DEONTIC Actor Action
`the rent, again and again` MEANS
    PARTY  Alice
    MUST   (Pay Alice `Ms Ng` 1500)
    WITHIN 30
    HENCE  `the rent, again and again`
    LEST   BREACH BY Alice BECAUSE "the rent was not paid"
```

Alice pays on day 30 and on day 60.
On day 75 she hands back the keys and moves out:

```l4
#TRACE `the rent, again and again` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500    AT 30
    PARTY Alice DOES Pay Alice `Ms Ng` 1500    AT 60
    PARTY Alice DOES `Hand back the keys` Alice AT 75
    (WAITUNTIL 91)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY Alice
    BECAUSE "the rent was not paid"
    AT 90
```

She is gone, and she still owes rent.
Nothing in the rule says that the lease can end, so it does not.
The rest of this page puts that right, and **the rent rule itself never changes**: an ending is a line written over it.

---

## Step 2: A Last Day

`EXPIRES ON` gives a contract its last day.
What ends is written under the line, further to the right:

```l4
GIVETH A DEONTIC Actor Action
`a let of a hundred days` MEANS
    EXPIRES ON 100
        `the rent, again and again`
    HENCE  PARTY  `Ms Ng`
           MUST   (Pay `Ms Ng` Alice 500)
           WITHIN 14
           LEST   BREACH BY `Ms Ng` BECAUSE "the deposit was not returned"
```

Read it as: the rent, again and again, through day 100; and then Ms Ng has fourteen days to return the deposit.
The `HENCE` starts in the same column as `EXPIRES`, and not further right with the rent, so it says what follows the ending.

Alice pays on days 30, 60 and 90, and the hundredth day passes:

```l4
#TRACE `a let of a hundred days` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 30
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 60
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 90
    (WAITUNTIL 101)
```

```
Result:
  PARTY `Ms Ng` MUST Pay `Ms Ng` Alice 500 WITHIN 13 HENCE FULFILLED LEST (BREACH BY `Ms Ng` BECAUSE "the deposit was not returned")
  NOTE: the clock stands at 101

Notes:
  The last day, 100, is over. Ended unfinished: PARTY Alice MUST Pay Alice `Ms Ng` 1500, due by 120.
```

Two things to see.

- **The deposit is what is owed now.** Its fourteen days count from day 100, so on day 101 there are 13 left.
- **The next rent is gone, and L4 says so.** After the payment on day 90 another was due by day 120. The lease ended first, so it fell away, and the `Notes:` line names it. If your lease wants a third of a month's rent for those last ten days, you have to write that.

The last day itself still counts: a rent paid on day 100 is paid in time.

---

## Step 3: Until Somebody Acts

`UNTIL` ends a contract when somebody does something:

```l4
GIVETH A DEONTIC Actor Action
`a let until Alice leaves` MEANS
    UNTIL PARTY Alice DOES `Hand back the keys` Alice
        `the rent, again and again`
    HENCE  PARTY  `Ms Ng`
           MUST   (Pay `Ms Ng` Alice 500)
           WITHIN 14
           LEST   BREACH BY `Ms Ng` BECAUSE "the deposit was not returned"
```

After `UNTIL` comes who does what, in the words you already use for an event: `PARTY … DOES …`.
These are the events of Step 1 again, and Ms Ng returns the deposit on day 80:

```l4
#TRACE `a let until Alice leaves` AT 0 WITH
    PARTY Alice   DOES Pay Alice `Ms Ng` 1500     AT 30
    PARTY Alice   DOES Pay Alice `Ms Ng` 1500     AT 60
    PARTY Alice   DOES `Hand back the keys` Alice AT 75
    PARTY `Ms Ng` DOES Pay `Ms Ng` Alice 500      AT 80
    (WAITUNTIL 91)
```

```
Result:
  FULFILLED

Notes:
  The part under UNTIL ended at 75. Ended unfinished: PARTY Alice MUST Pay Alice `Ms Ng` 1500, due by 90.
```

The rent that made Alice a defaulter in Step 1 ended with the lease.

**`UNTIL` says what happens, and not whether it was allowed.**
Handing back the keys ends the lease, full stop.
If leaving early costs Alice something, say what in the `HENCE`.

### Whichever comes first

A lease can have both.
Write the two lines one under the other:

```l4
GIVETH A DEONTIC Actor Action
`a let of a hundred days, or until Alice leaves` MEANS
    UNTIL PARTY Alice DOES `Hand back the keys` Alice
    EXPIRES ON 100
        `the rent, again and again`
```

If Alice hands back the keys on day 45, it ends on day 45.
If she never does, it ends when day 100 is over.
The companion file plays both.

---

## Step 4: A Month's Notice

Often the act does not end the lease on the spot.
It names the day on which the lease will end:

```l4
GIVETH A DEONTIC Actor Action
`a let with a month's notice` MEANS
    EXPIRES ON day
        WHEN PARTY Alice DOES `Give notice` Alice day PROVIDED day AT LEAST (THE TIME OF THE ACTION PLUS 30)
        `the rent, again and again`
    HENCE  PARTY  `Ms Ng`
           MUST   (Pay `Ms Ng` Alice 500)
           WITHIN 14
           LEST   BREACH BY `Ms Ng` BECAUSE "the deposit was not returned"
```

There is still a last day, but Alice chooses it.
The line that starts with `WHEN` says whose act sets the day: here, Alice giving notice.
`day` is a blank, like the blank amount in [What Follows](what-follows.md): it takes whatever day her notice names.
The `PROVIDED` is the month: the day has to be at least thirty days after the day on which she gives notice, which L4 calls `THE TIME OF THE ACTION`.

On day 40 Alice gives notice for day 75.
**The lease goes on until then**, so the rent due by day 60 is still owed.
She pays it, and day 75 passes:

```l4
#TRACE `a let with a month's notice` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 30
    PARTY Alice DOES `Give notice` Alice 75 AT 40
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 60
    (WAITUNTIL 76)
```

```
Result:
  PARTY `Ms Ng` MUST Pay `Ms Ng` Alice 500 WITHIN 13 HENCE FULFILLED LEST (BREACH BY `Ms Ng` BECAUSE "the deposit was not returned")
  NOTE: the clock stands at 76

Notes:
  The last day, 75, is over. Ended unfinished: PARTY Alice MUST Pay Alice `Ms Ng` 1500, due by 90.
```

Had she named day 50, ten days ahead, the notice would have ended nothing, and L4 says that too:

```l4
#TRACE `a let with a month's notice` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 30
    PARTY Alice DOES `Give notice` Alice 50 AT 40
    (WAITUNTIL 55)
```

```
Notes:
  The notice at 40 did not meet its condition, so it ends nothing.
```

The answer above that note is the lease, written out and still running.

**What does not work yet: a notice cannot put the end off.**
If Alice gives notice for day 75, thinks again and gives another for day 120, the lease still ends on day 75.
Of the notices that meet the condition, the one that names the earliest day counts:

```l4
#TRACE `a let with a month's notice` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500  AT 30
    PARTY Alice DOES `Give notice` Alice 75  AT 40
    PARTY Alice DOES `Give notice` Alice 120 AT 50
    PARTY Alice DOES Pay Alice `Ms Ng` 1500  AT 60
    (WAITUNTIL 76)
```

```
Notes:
  The last day, 75, is over. Ended unfinished: PARTY Alice MUST Pay Alice `Ms Ng` 1500, due by 90.
```

What a contract can allow is that a notice is _taken back_.
That is one more line, `UNLESS`, and the [reference page](../../reference/regulative/UNTIL.md#ending-on-notice) shows it.

---

## Step 5: Because the Other Side Has Failed

Ms Ng may end the lease too, but only if a rent was late.
So her line needs a condition about what has happened to the rent.

First the rent, with a late fee as in [What Follows](what-follows.md): a rent that is missed can still be paid within fourteen more days, at $1,550.
Either way the next month follows.
Then the lease, with Ms Ng's line over it.
(This step has a [file of its own](how-a-contract-ends-for-cause.l4), with an act called `` `End the lease` ``.)

```l4
GIVETH A DEONTIC Actor Action
`the rent, with a late fee` MEANS
    PARTY  Alice
    MUST   (Pay Alice `Ms Ng` 1500)
    WITHIN 30
    HENCE  `the rent, with a late fee`
    LEST   PARTY  Alice
           MUST   (Pay Alice `Ms Ng` 1550)
           WITHIN 14
           HENCE  `the rent, with a late fee`
           LEST   BREACH BY Alice BECAUSE "the rent was not paid, even late"

GIVETH A DEONTIC Actor Action
`a let that late rent can end` MEANS
    UNTIL PARTY `Ms Ng` DOES `End the lease` `Ms Ng` PROVIDED EVER FAILED (PARTY Alice MUST Pay _ _ _)
        `the rent, with a late fee`
```

`EVER FAILED (PARTY Alice MUST Pay _ _ _)` asks: was there ever a payment that Alice had to make and missed?
A `Pay` has three details (who pays, who is paid, how much), and each `_` stands for one of them and means "whatever it was".
You always write `_` for every detail, so you cannot ask only about payments of $1,500.

On day 20 the first rent is not yet late, so Ms Ng's act ends nothing:

```l4
#TRACE `a let that late rent can end` AT 0 WITH
    PARTY `Ms Ng` DOES `End the lease` `Ms Ng` AT 20
```

The answer is the lease, written out and still running, with `the clock stands at 20` under it.
On day 30 it would be the same, because the rent can still be paid that day.

On day 35 it is another matter.
The rent due by day 30 did not come:

```l4
#TRACE `a let that late rent can end` AT 0 WITH
    PARTY `Ms Ng` DOES `End the lease` `Ms Ng` AT 35
```

```
Result:
  PARTY Alice MUST Pay Alice `Ms Ng` 1550 WITHIN 9 HENCE `the rent, with a late fee` LEST (BREACH BY Alice BECAUSE "the rent was not paid, even late")
  NOTE: the clock stands at 35

Notes:
  The part under UNTIL ended at 35. Kept, for an earlier failure: PARTY Alice MUST Pay Alice `Ms Ng` 1550, due by 44.
```

The lease is over, and **Alice still owes the $1,550**.
In the steps before this one, whatever was pending fell away.
Here it is kept, because it is there on account of a failure.
That is the rule for every ending in L4:

> What is pending **because somebody failed** is kept: what they still have to do, and what the other side may claim for it.
> Everything else that was pending ends with the contract.

The answer above still shows a `HENCE` with the next month's rent, but that will not start again.
If she pays on day 40 the answer is `FULFILLED`, and a note says that what would come next "does not start, because the part it is in ended at 35".

### Late once, or still unpaid?

`EVER FAILED` means what it says.
If Alice was late once and then paid the $1,550, the answer is still yes, and Ms Ng can end the lease months later.
If your lease lets her do so only while a late rent is unpaid, ask for that:

```l4
GIVETH A DEONTIC Actor Action
`a let that unpaid rent can end` MEANS
    UNTIL PARTY `Ms Ng` DOES `End the lease` `Ms Ng` PROVIDED OUTSTANDING (PARTY Alice MUST Pay _ _ _ UNDER LEST)
        `the rent, with a late fee`
```

`OUTSTANDING` asks whether a payment is still open.
`UNDER LEST` narrows it to one that Alice owes because she missed an earlier one, which here is the $1,550.
So Ms Ng can end the lease on day 35, while it is open.
If Alice has paid it, the same act on day 50 ends nothing.
The companion file plays both.

When a file asks such a question, L4 also prints a list headed `Norm log:` under each answer.
"Norm" is a lawyer's word for a duty, a permission or a ban, and the list says when each one began and what became of it.
It is where L4 looks up the question.
You can skip it, or read it if an answer surprises you.

---

## Step 6: What Has to Outlast the Lease

The rule in Step 5, that what is there because of a failure is kept and everything else ends, has a consequence that is easy to miss.
Think of the receipt that Ms Ng owes for the last rent.
She does not owe it because somebody failed.
She owes it because Alice _paid_.
So if it is written inside the part that ends, it ends too:

```l4
GIVETH A DEONTIC Actor Action
`the last rent, and its receipt inside` MEANS
    UNTIL PARTY Alice DOES `Hand back the keys` Alice
        PARTY  Alice
        MUST   (Pay Alice `Ms Ng` 1500)
        WITHIN 30
        HENCE  PARTY  `Ms Ng`
               MUST   (Receipt `Ms Ng` Alice 1500)
               WITHIN 5
               LEST   BREACH BY `Ms Ng` BECAUSE "no receipt was issued"
        LEST   BREACH BY Alice BECAUSE "the rent was not paid"

#TRACE `the last rent, and its receipt inside` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500    AT 28
    PARTY Alice DOES `Hand back the keys` Alice AT 29
```

```
Result:
  FULFILLED

Notes:
  The part under UNTIL ended at 29. Ended unfinished: PARTY `Ms Ng` MUST Receipt `Ms Ng` Alice 1500, due by 33.
```

Alice paid, left the next day, and has no receipt and no claim to one.
You do not have to spot this yourself.
When L4 checks the file it warns you, before anything is played:

```
If this contract is ended after PARTY Alice DOES Pay Alice `Ms Ng` 1500 and before this is done, it is dropped:

  PARTY `Ms Ng` MUST Receipt `Ms Ng` Alice 1500 WITHIN 5

What follows from a failure is kept, and what follows from a performance is not (the ending on line 166).
To keep it, take it out of the part that ends, and write beside that part, joined with RAND:

  PARTY Alice MAY Pay Alice `Ms Ng` 1500 WITHIN 30 HENCE (PARTY `Ms Ng` MUST Receipt `Ms Ng` Alice 1500 WITHIN 5 LEST (BREACH BY `Ms Ng` BECAUSE "no receipt was issued"))

The clause is a MAY, and not the MUST of the duty it waits for: the duty itself stays in the part, and a MUST beside the part would still be owed when the part has ended, and be breached when its time is over.
```

(The line number is that of the `UNTIL` in the companion file.)

**What has to outlast the contract is written beside the part that ends, and not in it.**
`RAND`, "all of these", joins the two, and brackets show where the part that ends stops:

```l4
GIVETH A DEONTIC Actor Action
`a receipt, if the rent is paid` MEANS
    PARTY  Alice
    MAY    (Pay Alice `Ms Ng` 1500)
    WITHIN 30
    HENCE  PARTY  `Ms Ng`
           MUST   (Receipt `Ms Ng` Alice 1500)
           WITHIN 5
           LEST   BREACH BY `Ms Ng` BECAUSE "no receipt was issued"

GIVETH A DEONTIC Actor Action
`the last rent, and its receipt beside` MEANS
    (UNTIL PARTY Alice DOES `Hand back the keys` Alice
        PARTY  Alice
        MUST   (Pay Alice `Ms Ng` 1500)
        WITHIN 30
        LEST   BREACH BY Alice BECAUSE "the rent was not paid")
    RAND `a receipt, if the rent is paid`
```

The clause about the receipt says `MAY`, because the duty to pay is already in the lease.
All this clause has to say is: _if_ Alice pays, a receipt is due.
One payment counts for both sides of a `RAND`, so Alice still pays once.

The same two events now leave the receipt owed:

```
Result:
  FULFILLED RAND PARTY `Ms Ng` MUST Receipt `Ms Ng` Alice 1500 WITHIN 4 HENCE FULFILLED LEST (BREACH BY `Ms Ng` BECAUSE "no receipt was issued")
  NOTE: the clock stands at 29
```

The first `FULFILLED` is the lease, which is over; the part after `RAND` is what is still owed.
If no receipt comes by day 33, the last of the five days, Ms Ng is in breach.

The same goes for a price for work that was done, a warranty, or a promise to keep a secret after the job ends: write it beside.
L4 warns when one side has done what it had to do, and a duty of the other side that follows from it could be lost: a price, a receipt.
It does **not** warn in three cases, and those you have to remember:

- a ban, such as the promise of secrecy;
- a duty that follows a side's own act, such as a seller's warranty after the seller has delivered;
- a duty that follows an act that was only permitted, with `MAY`.

---

## Now You Try

> Alice also rents a parking space from Ms Ng, for $100 every thirty days.
> The arrangement runs through day 180.
> If Ms Ng sells the space before that, it ends on the day of the sale.

Write the acts, the price, and the arrangement.
Then play two stories: in one, Ms Ng sells the space on day 50; in the other, she never does, and Alice pays to the end.

<details>
<summary>Solution</summary>

```l4
DECLARE `Parking act` IS ONE OF
    `Pay for the space`  HAS payer IS AN Actor, amount IS A NUMBER
    `Sell the space`     HAS seller IS AN Actor

GIVETH A DEONTIC Actor `Parking act`
`the price of the space` MEANS
    PARTY  Alice
    MUST   (`Pay for the space` Alice 100)
    WITHIN 30
    HENCE  `the price of the space`
    LEST   BREACH BY Alice BECAUSE "the space was not paid for"

GIVETH A DEONTIC Actor `Parking act`
`the parking space` MEANS
    UNTIL PARTY `Ms Ng` DOES `Sell the space` `Ms Ng`
    EXPIRES ON 180
        `the price of the space`

#TRACE `the parking space` AT 0 WITH
    PARTY Alice   DOES `Pay for the space` Alice 100 AT 30
    PARTY `Ms Ng` DOES `Sell the space` `Ms Ng`      AT 50
```

The answer is `FULFILLED`, with a note that the part ended at 50 and that the payment due by day 60 ended unfinished.
The second story is in the companion file, and is `FULFILLED` too.

</details>

---

## What You Learned

- **An ending is a line written over the part that ends.** The part is indented under it and does not change. A `HENCE` in line with the ending says what follows.
- **`EXPIRES ON`** gives a last day, and that day still counts. **`UNTIL PARTY … DOES …`** ends the part when somebody acts. Several lines, one under the other, mean whichever comes first.
- **`EXPIRES ON day WHEN …`** lets a notice name the day. Until then the contract goes on. A second notice cannot put the day off.
- **`PROVIDED EVER FAILED (…)`** lets one side end the contract only when the other has failed.
- **What is pending because somebody failed is kept; everything else falls away.** A note names each duty that ended unfinished. A permission or a ban falls away without a note.
- **What has to outlast the contract is written beside it**, joined with `RAND`.

---

## Next Steps

- [When the Text Says Or](when-the-text-says-or.md) — "may end the lease, or must repair": when an "or" is an `UNTIL`, a `LEST` or an `IF`, and when it is an `ROR`
- [Keeping Something So](keeping-something-so.md) — the tenant keeps the flat insured, and the landlord keeps the heating working: duties about how things stand, and not about one act
- [`UNTIL` and `EXPIRES`](../../reference/regulative/UNTIL.md) — every form of the ending line, notices that can be withdrawn, and an ending inside an ending
- [Reading what became of a duty](../../reference/regulative/norm-log-read.md) — `EVER FAILED` and the eight other words like it
- [What is owed now: `l4 lts`](../../reference/regulative/lts-list.md) — a list of what is owed and by when, for a contract that is still running. The `l4 explore` command, which tries every path through a contract, does not follow one with an ending in it yet
- [Several Parties](several-parties.md) — more about `RAND`, all of these, and `ROR`, any of these
