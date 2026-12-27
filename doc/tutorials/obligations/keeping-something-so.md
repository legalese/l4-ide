# Keeping Something So

"The tenant shall keep the flat insured."
"The landlord shall keep the heating in working order."
Neither is done once and then over: each says how things have to stand, day after day.
This page writes both.

**Prerequisites:** [One Obligation](one-obligation.md) and [What Follows](what-follows.md).
Step 6 also uses `UNTIL`, from [How a Contract Ends](how-a-contract-ends.md).

**Complete example:** [keeping-something-so.l4](keeping-something-so.l4), which holds every example below, in the order the page presents them.
It uses `lasting`, one of the files of ready-made rules that come with L4 and are called its _libraries_.
If L4 says that it could not find a module named `lasting`, your version does not have it yet: it is in the `unstable` prereleases since December 2026, and not yet in the VS Code extension.
It is a draft, so the names in it may still change.

---

## What You'll Build

The same tenancy: Ms Ng lets a flat to Alice, this time for a year.

- **Alice keeps the flat insured from day 7 to the end.**
- **Ms Ng keeps the heating working. If it breaks down she has three days to repair it, or she pays Alice $100.**

Who can act, and what can be done:

```l4
DECLARE Actor IS ONE OF Alice, `Ms Ng`, `the insurer`

DECLARE Action IS ONE OF
    `Take out a policy`  HAS holder     IS AN Actor
                             `last day` IS A NUMBER
    `Cancel the policy`  HAS canceller  IS AN Actor
    `Report a fault`     HAS reporter   IS AN Actor
    `Repair the heating` HAS repairer   IS AN Actor
    Pay                  HAS payer  IS AN Actor
                             payee  IS AN Actor
                             amount IS A NUMBER
    `Hand back the keys` HAS tenant IS AN Actor
```

---

## Step 1: One Act Is Not Enough

The first idea is to write the insurance as an ordinary duty.
Alice must take out a policy within seven days:

```l4
GIVETH A DEONTIC Actor Action
`take out a policy, once` MEANS
    PARTY  Alice
    MUST   (`Take out a policy` Alice `any day`)
    WITHIN 7
    LEST   BREACH BY Alice BECAUSE "the flat was not insured"
```

`` `any day` `` is a blank: it takes whatever last day the policy has.
Alice takes out a policy on day 3, and it runs through day 100.
Then she forgets about it, and two hundred days go by:

```l4
#TRACE `take out a policy, once` AT 0 WITH
    PARTY Alice DOES `Take out a policy` Alice 100 AT 3
    (WAITUNTIL 200)
```

```
Result:
  FULFILLED
```

That is wrong.
The flat has not been insured since day 100, and L4 says that all is well.

It is not L4's mistake.
The rule asked for one act, and the act was done.
**A `MUST` is about something you do. This clause is about how things stand**, and that can change without anybody doing anything: the policy simply runs out.

So there are two things to say.
What does each act do to the insurance?
And from which day to which day does it have to be in order?

---

## Step 2: Say What Each Act Does

Put `IMPORT lasting` on the first line of the file.
Then write a rule that takes an act and says what it does to the insurance:

```l4
IMPORT lasting

GIVEN act IS AN Action
GIVETH A `Change`
`what each act does to the cover` act MEANS
    CONSIDER act
    WHEN `Take out a policy` who day THEN `in order at least through` day
    WHEN `Cancel the policy` who     THEN `out of order`
    OTHERWISE `no change`
```

`Change` is the library's name for "what an act does", and its possible answers are in the table below.
Read the rule aloud: if the act is taking out a policy, things are in order at least through the policy's last day; if it is cancelling the policy, they are out of order; any other act changes nothing.

The library gives you these answers to choose from:

| The act …                               | Answer                          |
| --------------------------------------- | ------------------------------- |
| has nothing to do with it               | `no change`                     |
| breaks it                               | `out of order`                  |
| mends it, with no last day              | `in order until changed`        |
| puts it in order up to a day            | `in order at least through` day |
| replaces what there was, up to that day | `in order only through` day     |

The last two differ when there is a policy already.
Say that one runs through day 365, and Alice takes out another through day 100.
With `in order at least through`, she is still covered to day 365, by the first.
With `in order only through`, the new policy takes the place of the old one, and she is covered to day 100.

**Something that runs out by itself has to be given its last day.**
Nobody reports that a policy has run out, so L4 has to be told on the day it is taken out.

**The cover starts on the day of the act.**
If Alice buys a policy on day 90 that starts only on day 105, write it into the story on day 105, or L4 will think that she was covered all along.

(When you run a file with `IMPORT lasting` in it, L4 prints a message about the library that begins "`in order` can start itself again".
It is information, and not an error.)

---

## Step 3: Write the Duty

Now the duty itself.
`lasting duty` is a rule in the library, and you fill in its eight lines:

```l4
GIVETH A DEONTIC Actor Action
`Alice keeps the flat insured` MEANS
    `lasting duty` WITH
        `liable, whoever acts`     IS Alice
        `what each act changes`    IS `what each act does to the cover`
        `watched from`             IS 0
        `at first it is`           IS `out of order`
        `must be in order from`    IS 7
        `must be in order through` IS 365
        `if it is out of order`    IS `one failure ends the duty`
        `the consequence`          IS BREACH BY Alice BECAUSE "the flat was not insured"
```

In order, they say:

1. **Alice** answers for it, whoever does the act that puts things wrong.
2. This is **the rule from Step 2**.
3. We watch **from day 0**, the day the lease starts. This has to be the day on which the story starts; if it is another day, L4 refuses to answer and says why.
4. On that day the flat is **not insured** yet.
5. It has to be insured **from day 7** …
6. … **through day 365**. Both days are included.
7. **One failure** is the end of it.
8. That failure is **a breach by Alice**.

---

## Step 4: Play It Forward

The policy runs through day 100, and nobody says that it has run out:

```l4
#TRACE `Alice keeps the flat insured` AT 0 WITH
    PARTY Alice DOES `Take out a policy` Alice 100 AT 3
    (WAITUNTIL 200)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY Alice
    BECAUSE "the flat was not insured"
    AT 101
```

Day 101 is the first day without insurance.
She has until the end of that day to take out a new policy, which would start on it and leave no gap.
She does not, so the breach is dated day 101.

If she takes out a second policy before the first runs out, all is well:

```l4
#TRACE `Alice keeps the flat insured` AT 0 WITH
    PARTY Alice DOES `Take out a policy` Alice 100 AT 3
    PARTY Alice DOES `Take out a policy` Alice 365 AT 95
    (WAITUNTIL 366)
```

```
Result:
  FULFILLED
```

And if the insurer cancels her policy on day 50, it is still Alice who is in breach, on that day:

```l4
#TRACE `Alice keeps the flat insured` AT 0 WITH
    PARTY Alice         DOES `Take out a policy` Alice 365       AT 3
    PARTY `the insurer` DOES `Cancel the policy` `the insurer`   AT 50
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY Alice
    BECAUSE "the flat was not insured"
    AT 50
```

Here there is no extra day: being cancelled is itself the failure, also if she buys a new policy the same afternoon.
A clause that gives her time to find another insurer is written with days to put it right, as in Step 5.

That it is Alice's breach is what `liable, whoever acts` means.
If your clause excuses her when it is not her doing, this is not the right rule for it.

### While it is still running

Stop the story on day 50, with the policy in force, and `l4 run` prints a long line with `UNTIL ANY PARTY` in it.
That is the library's own rule keeping watch, and it is not meant for reading.
Ask `l4 lts` instead:

```bash
l4 lts keeping-something-so.l4
```

`l4 lts` lists what is owed at the end of each story in the file.
For this one it says `Standing: in progress`, and the last line is the one to look at: `Next deadline: 100`, the last day of the policy.

---

## Step 5: Days to Put It Right

Things break down.
The clause about the heating does not blame Ms Ng for that; it gives her three days.

First, what each act does:

```l4
GIVEN act IS AN Action
GIVETH A `Change`
`what each act does to the heating` act MEANS
    CONSIDER act
    WHEN `Report a fault` who     THEN `out of order`
    WHEN `Repair the heating` who THEN `in order until changed`
    OTHERWISE `no change`
```

A repaired heating has no last day, so the answer is `in order until changed`.

**L4 knows only what the story tells it.**
If the heating breaks down and nobody reports it, nothing has happened.
That is why the act is called `` `Report a fault` ``: it is the report that starts the three days.

Then the duty.
Two of its lines are different in kind from Alice's:

```l4
GIVETH A DEONTIC Actor Action
`Ms Ng keeps the heating working` MEANS
    `lasting duty` WITH
        `liable, whoever acts`     IS `Ms Ng`
        `what each act changes`    IS `what each act does to the heating`
        `watched from`             IS 0
        `at first it is`           IS `in order until changed`
        `must be in order from`    IS 0
        `must be in order through` IS 365
        `if it is out of order`    IS `days to put it right` 3
        `the consequence`          IS PARTY  `Ms Ng`
                                      MUST   (Pay `Ms Ng` Alice 100)
                                      WITHIN 14
                                      LEST   BREACH BY `Ms Ng` BECAUSE "the heating was not repaired, and nothing was paid for it"
```

- **`` `days to put it right` 3 ``**: it is a failure only when three days have passed without a repair.
- **The consequence is a duty and not a breach.** What follows a failure can be anything you could write after a `LEST`.

A fault on day 40 that is repaired on day 42 costs nothing:

```l4
#TRACE `Ms Ng keeps the heating working` AT 0 WITH
    PARTY Alice   DOES `Report a fault` Alice       AT 40
    PARTY `Ms Ng` DOES `Repair the heating` `Ms Ng` AT 42
    (WAITUNTIL 366)
```

```
Result:
  FULFILLED
```

A repair on day 43, the last of the three days, would still be in time.
If there is none, she owes the $100 from then on, and has fourteen days to pay it.
Here she does neither:

```l4
#TRACE `Ms Ng keeps the heating working` AT 0 WITH
    PARTY Alice   DOES `Report a fault` Alice       AT 40
    (WAITUNTIL 60)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY `Ms Ng`
    BECAUSE "the heating was not repaired, and nothing was paid for it"
    AT 57
```

Day 57 is 43 plus 14.
With a consequence like this one, the duty itself goes on after a failure: if she pays, and repairs the heating, and it breaks down again, the three days start again.
(A consequence that is a `BREACH` ends the story there.)
If she owes the $100 twice at the same time, one payment of $100 settles both, because nothing in the act says which failure it is for.

There is a third choice for that line, `each failure counts`: there are no days to put it right, and the duty goes on after a failure.

---

## Step 6: For as Long as the Lease Lasts

Nobody writes "keep the flat insured through day 365".
A lease says "for the term of this lease", and the lease may end early.
So leave the last day out, with `no end`, and let the lease end the duty:

```l4
GIVETH A DEONTIC Actor Action
`the lease` MEANS
    UNTIL PARTY Alice DOES `Hand back the keys` Alice
        `the rent, again and again`
        RAND `Alice keeps the flat insured, with no last day`
```

(`` `Alice keeps the flat insured, with no last day` `` is the duty of Step 3 with `` `must be in order through` IS `no end` ``.
The companion file has it, and the rent.)

Alice moves out on day 45.
Her policy runs out on day 100, and by then nobody minds:

```l4
#TRACE `the lease` AT 0 WITH
    PARTY Alice DOES `Take out a policy` Alice 100 AT 3
    PARTY Alice DOES Pay Alice `Ms Ng` 1500        AT 30
    PARTY Alice DOES `Hand back the keys` Alice    AT 45
    (WAITUNTIL 200)
```

```
Result:
  FULFILLED

Notes:
  The part under UNTIL ended at 45. Ended unfinished: PARTY Alice MUST Pay Alice `Ms Ng` 1500, due by 60.
```

Had she stayed and paid the rent on days 60 and 90, she would have been in breach on day 101, as in Step 4.

In a file that has both a repeating rule, such as the rent, and a lasting duty, L4 warns that it could not check that the repeating rule ever stops starting itself.
Here the warning is needless: each new rent waits for the last one to be paid.
Say so on a line above the rule, and the warning goes away; the companion file has `@ends-because each new rent waits for the last one to be paid`.

---

## Which Kind of Clause Is It?

Three sentences from three contracts, and three ways to write them:

| The clause                                                       | Ask yourself                                                         | Write                |
| ---------------------------------------------------------------- | -------------------------------------------------------------------- | -------------------- |
| "The solicitor shall send the client a bill within 30 days."     | Is there one act that settles it?                                    | `MUST`               |
| "The solicitor shall not disclose what the client tells them."   | Is each act a wrong by itself, with nothing to end?                  | `SHANT`, a ban       |
| "The solicitor shall stay insured for as long as they practise." | Does something begin with one act and end with another, or on a day? | `` `lasting duty` `` |

The second kind is easily taken for the third, because "shall keep the client's affairs confidential" also sounds like a state.
But no act starts confidentiality, and no act restores it.
There are only disclosures, and each of them is a breach.

---

## What It Does Not Do

- **It does not count.** It knows "in order" or "out of order", and not how many policies there are. If Alice has two and cancels one, L4 takes that for the end of all her cover, and reports a breach. That is wrong, and nothing warns you.
- **It does not add up.** "Keep at least $1,000 in the account" depends on every payment in and out. Let somebody report the balance, and let the report say whether things are in order.
- **It does not measure how long something was wrong.** "$10 for each day without heating" has to be worked out another way.
- **`l4 explore`**, which tries every path through a contract, does not follow one with a lasting duty in it yet. It says so and stops.

---

## Now You Try

> Alice shall keep the smoke alarm working for the 180 days of the lease.
> It works when she moves in.
> When somebody reports that it is dead, she has two days to change the battery.
> If she does not, she is in breach.

Write the acts, what each one does, and the duty.
Then try it twice, with a dead alarm reported on day 20: once with a new battery on day 22, and once with a new battery on day 23.

<details>
<summary>Solution</summary>

```l4
DECLARE `Alarm act` IS ONE OF
    `Report a dead alarm` HAS reporter IS AN Actor
    `Change the battery`  HAS changer  IS AN Actor

GIVEN act IS AN `Alarm act`
GIVETH A `Change`
`what each act does to the alarm` act MEANS
    CONSIDER act
    WHEN `Report a dead alarm` who THEN `out of order`
    WHEN `Change the battery` who  THEN `in order until changed`

GIVETH A DEONTIC Actor `Alarm act`
`Alice keeps the smoke alarm working` MEANS
    `lasting duty` WITH
        `liable, whoever acts`     IS Alice
        `what each act changes`    IS `what each act does to the alarm`
        `watched from`             IS 0
        `at first it is`           IS `in order until changed`
        `must be in order from`    IS 0
        `must be in order through` IS 180
        `if it is out of order`    IS `days to put it right` 2
        `the consequence`          IS BREACH BY Alice BECAUSE "the smoke alarm did not work"
```

With the battery on day 22 and a `(WAITUNTIL 181)` after it, the answer is `FULFILLED`.
With the battery on day 23 it is a breach by Alice on day 22, the last of her two days.

</details>

---

## What You Learned

- **A `MUST` is met by one act.** A clause about how things stand needs a lasting duty.
- **You say two things**: what each act does (`in order at least through` a day, `out of order`, `no change`), and from which day to which day it has to be in order.
- **What runs out by itself needs its last day.** If nothing new is there by the end of the day after it, things are out of order from that day.
- **The person you name is liable, whoever acts.**
- **`` `days to put it right` ``** gives time for a repair, and the consequence can be a duty, such as paying, and not only a breach.
- **`no end`**, under an `UNTIL` or an `EXPIRES`, makes the duty last as long as the contract.

---

## Next Steps

- [`lasting`](../../reference/libraries/lasting.md) — every line and every answer, duties that begin later in a contract, and ending a contract when such a duty has failed
- [How a Contract Ends](how-a-contract-ends.md) — `UNTIL` and `EXPIRES`, step by step
- [`UNTIL` and `EXPIRES`](../../reference/regulative/UNTIL.md) — the reference page
- [Several Parties](several-parties.md) — three flatmates and one rent
