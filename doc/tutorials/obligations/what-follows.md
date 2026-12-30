# What Follows

What to write after `HENCE` and after `LEST`: a receipt follows a payment, a late fee follows a missed one, and a guarantor pays when the tenant does not.

**Prerequisites:** [One Obligation](one-obligation.md) — the five parts of an obligation, `#TRACE`, and the three things the screen can say. This page assumes you have met all three and can read the "still owed" line.

**Complete example:** [what-follows.l4](what-follows.l4), which holds every example below that runs today, in the order the page presents them.

---

## What You'll Build

The same tenancy. Ms Ng lets a flat to Alice; the rent is $1,500, due by the seventh day of the month. [One Obligation](one-obligation.md) wrote the rent clause on its own, with `HENCE FULFILLED` and `LEST BREACH`. A real lease rarely stops there. It says what comes next:

- **When Alice pays, Ms Ng must issue a receipt within five days.**
- **If Alice misses the seventh, she may still pay within fourteen more days, with a $50 late fee.**
- **Alice may pay more than the rent, and the receipt is for whatever she paid.**
- **Alice's father, Mr Lim, guarantees the rent** — and there are two quite different things that sentence can mean.
- **The receipt is counted from the day the rent fell due, and the deposit comes back no sooner than fourteen days after the last month's rent** — deadlines measured from somewhere other than "now".

Each of those is written by putting something other than `FULFILLED` or `BREACH` after `HENCE` or `LEST`. What goes there is another obligation. That is the whole idea of this page: **the two "then what" lines can each name a further obligation, and a lease is a chain of them.**

---

## Step 1: A Receipt Follows the Payment

Here is the rent clause with the receipt written into its `HENCE`:

```l4
GIVETH A DEONTIC Actor Action
`rent, then receipt` MEANS
    PARTY  Alice
    MUST   (Pay Alice `Ms Ng` 1500)
    WITHIN 7
    HENCE  PARTY  `Ms Ng`
           MUST   (Receipt `Ms Ng` Alice 1500)
           WITHIN 5
           HENCE  FULFILLED
           LEST   BREACH BY `Ms Ng` BECAUSE "no receipt was issued"
    LEST   BREACH BY Alice BECAUSE "the rent was not paid by the seventh day"
```

Read it from the outside in. The outer obligation is Alice's: pay by day 7, or breach. Its `HENCE` — what follows if she does — is a second, complete obligation, indented underneath: Ms Ng must issue a receipt within five days, or she is the one in breach. The second obligation has its own five parts, its own deadline and its own `HENCE` and `LEST`, and the chain ends at its `HENCE FULFILLED`.

(`Receipt` is a new act in this file's cast — an issuer, who it is to, and an amount — and Mr Lim, who arrives in Step 4, is a new person in it. The companion file declares both.)

Alice pays on day 6, and Ms Ng issues the receipt on day 11:

```l4
#TRACE `rent, then receipt` AT 0 WITH
    PARTY Alice   DOES Pay Alice `Ms Ng` 1500     AT 6
    PARTY `Ms Ng` DOES Receipt `Ms Ng` Alice 1500 AT 11
```

```
Result:
  FULFILLED
```

**The second clock starts when the first obligation is done.** Ms Ng's five days run from day 6, when Alice paid, so day 11 is the last day. A receipt on day 12 is one day late:

```l4
#TRACE `rent, then receipt` AT 0 WITH
    PARTY Alice   DOES Pay Alice `Ms Ng` 1500     AT 6
    PARTY `Ms Ng` DOES Receipt `Ms Ng` Alice 1500 AT 12
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY `Ms Ng`
    BECAUSE "no receipt was issued"
    AT 11
```

Notice who is in breach. Alice did everything she had to. The chain moved on to Ms Ng's obligation, and that is the one that failed, so the screen names Ms Ng and prints the sentence written against her obligation, not Alice's.

Now stop the story after Alice's payment:

```l4
#TRACE `rent, then receipt` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 6
```

```
Result:
  PARTY `Ms Ng` MUST Receipt `Ms Ng` Alice 1500 WITHIN 5 HENCE FULFILLED LEST (BREACH BY `Ms Ng` BECAUSE "no receipt was issued")
  NOTE: the clock stands at 6
```

The "still owed" line no longer mentions Alice at all. What is still owed is the receipt, and it is owed by Ms Ng. A chain, played forward, shows you only the link you have reached.

And if Alice never pays, the receipt never becomes due, because the chain never gets that far:

```l4
#TRACE `rent, then receipt` AT 0 WITH
    (WAITUNTIL 8)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY Alice
    BECAUSE "the rent was not paid by the seventh day"
    AT 7
```

---

## Step 2: A Second Chance Follows a Missed Payment

`LEST` can do the same thing. Instead of ending the story in breach, it can name the obligation that arises _because_ the first one was missed. The lease gives Alice fourteen more days, at $50 more:

```l4
GIVETH A DEONTIC Actor Action
`rent, with a late fee` MEANS
    PARTY  Alice
    MUST   (Pay Alice `Ms Ng` 1500)
    WITHIN 7
    HENCE  FULFILLED
    LEST   PARTY  Alice
           MUST   (Pay Alice `Ms Ng` 1550)
           WITHIN 14
           HENCE  FULFILLED
           LEST   BREACH BY Alice BECAUSE "the rent and the late fee were not paid"
```

This is how a lease says "grace period", "penalty" or "cure": the failure of one obligation is not the end, it is the start of a harsher one. The inner obligation's own `LEST` is a plain `BREACH`, and that is where the chain ends: a file of obligations has to end somewhere, and every chain ends at a `FULFILLED` or a `BREACH`.

Alice misses the seventh, then pays $1,550 on day 15:

```l4
#TRACE `rent, with a late fee` AT 0 WITH
    (WAITUNTIL 8)
    PARTY Alice DOES Pay Alice `Ms Ng` 1550 AT 15
```

```
Result:
  FULFILLED
```

Look at what is owed on day 8, when the miss has just come to light:

```l4
#TRACE `rent, with a late fee` AT 0 WITH
    (WAITUNTIL 8)
```

```
Result:
  PARTY Alice MUST Pay Alice `Ms Ng` 1550 WITHIN 13 HENCE FULFILLED LEST (BREACH BY Alice BECAUSE "the rent and the late fee were not paid")
  NOTE: the clock stands at 8
```

The original obligation is gone; the second chance is what stands, with thirteen days left on its clock. **Where does the second clock start?** At day 7 — the deadline Alice missed — and not at day 8, the day the miss came to light. Fourteen days from day 7 is day 21, which is what a lease saying "fourteen more days from the seventh" means; on day 8, one of those days has already gone. L4 only _learns_ that a deadline has passed when the next event arrives, but the second obligation is counted from the deadline regardless of when that is, so a tenant who misses the seventh and then goes quiet does not gain a day for every day of silence. The `(WAITUNTIL 8)` that every miss on this page begins with is there to show the miss on the screen before anything else happens; it does not set the clock.

Alice pays the plain rent on day 15, forgetting the fee:

```l4
#TRACE `rent, with a late fee` AT 0 WITH
    (WAITUNTIL 8)
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 15
```

```
Result:
  PARTY Alice MUST Pay Alice `Ms Ng` 1550 WITHIN 6 HENCE FULFILLED LEST (BREACH BY Alice BECAUSE "the rent and the late fee were not paid")
  NOTE: the clock stands at 15
```

Not the payment the second chance asks for, so it is passed over, and she has six days left — until day 21 — to make the right one. And if nobody does anything for a month, both chances are gone and the sentence on the screen is the inner one:

```l4
#TRACE `rent, with a late fee` AT 0 WITH
    (WAITUNTIL 8)
    (WAITUNTIL 40)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY Alice
    BECAUSE "the rent and the late fee were not paid"
    AT 21
```

So the two "then what" lines are symmetrical. `HENCE` names what the good outcome leads to; `LEST` names what the bad one leads to; either may be `FULFILLED`, `BREACH`, or another obligation; and a chain can go as deep as the lease does.

---

## Step 3: Paying Any Amount, and Handing It On

Every payment so far has required an exact figure: this payment and no other. Sometimes the clause is looser. Alice may pay the rent together with something towards the deposit, and the receipt should be for whatever she paid. So the act has to accept _any_ amount, then decide whether it was enough, then carry the amount forward into the receipt.

Leave the amount as a blank, and test it with `PROVIDED`:

```l4
GIVETH A DEONTIC Actor Action
`rent, receipt for the amount paid` MEANS
    PARTY  Alice
    MUST   Pay Alice `Ms Ng` amount PROVIDED amount AT LEAST 1500
    WITHIN 7
    HENCE  `a receipt to` Alice amount
    LEST   BREACH BY Alice BECAUSE "the rent was not paid by the seventh day"
```

Three new things on the `MUST` line, and one on the `HENCE` line.

`amount` here is a shape to be matched rather than a value to be equalled: a payment from Alice to Ms Ng of _some_ amount. The word `amount` — any word would do, so long as it is not already defined — names nothing you have defined anywhere; it is a blank, and the event that matches the shape fills it in. Then `PROVIDED amount AT LEAST 1500` is the test: a payment counts only if the blank, once filled, passes it. A payment that fails the test is passed over as if it had not fitted at all.

On the `HENCE` line, the blank is handed on. `` `a receipt to` Alice amount `` is a rule being used with two inputs, the way [One Obligation](one-obligation.md) used `Pay` with three — and the rule is one that gives an obligation:

```l4
GIVEN who    IS AN Actor
      amount IS A NUMBER
GIVETH A DEONTIC Actor Action
`a receipt to` who amount MEANS
    PARTY  `Ms Ng`
    MUST   (Receipt `Ms Ng` who amount)
    WITHIN 5
    HENCE  FULFILLED
    LEST   BREACH BY `Ms Ng` BECAUSE "no receipt was issued"
```

Given a person and an amount, it gives the obligation to issue that person a receipt for that amount. This is the ordinary `GIVEN … GIVETH …` rule you already know; the only novelty is that what it gives is an obligation. So the chain now reads: Alice pays some amount that is at least the rent; _hence_ Ms Ng must issue a receipt for that amount.

Alice pays $1,600 on day 6, and the receipt on day 9 is for $1,600:

```l4
#TRACE `rent, receipt for the amount paid` AT 0 WITH
    PARTY Alice   DOES Pay Alice `Ms Ng` 1600     AT 6
    PARTY `Ms Ng` DOES Receipt `Ms Ng` Alice 1600 AT 9
```

```
Result:
  FULFILLED
```

Stop the story after the payment:

```l4
#TRACE `rent, receipt for the amount paid` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1600 AT 6
```

```
Result:
  PARTY `Ms Ng` MUST Receipt `Ms Ng` who amount WITHIN 5 HENCE FULFILLED LEST (BREACH BY `Ms Ng` BECAUSE "no receipt was issued")
  NOTE: the clock stands at 6
```

The receipt is owed — but the screen writes it with the rule's own input names, `who` and `amount`, rather than Alice and 1600. The figure has been carried in (the next example proves it, by offering a receipt for the wrong amount); the screen does not print it in a "still owed" line.

A receipt for $1,500 is not the receipt that is owed, and by day 12 Ms Ng is in breach:

```l4
#TRACE `rent, receipt for the amount paid` AT 0 WITH
    PARTY Alice   DOES Pay Alice `Ms Ng` 1600     AT 6
    PARTY `Ms Ng` DOES Receipt `Ms Ng` Alice 1500 AT 9
    (WAITUNTIL 12)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY `Ms Ng`
    BECAUSE "no receipt was issued"
    AT 11
```

And a payment of $1,000 on day 3 fails the test, so it is passed over and the clock moves on:

```l4
#TRACE `rent, receipt for the amount paid` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1000 AT 3
```

```
Result:
  PARTY Alice MUST Pay Alice `Ms Ng` amount PROVIDED (amount AT LEAST 1500) WITHIN 4 HENCE (`a receipt to` OF Alice, amount) LEST (BREACH BY Alice BECAUSE "the rent was not paid by the seventh day")
  NOTE: the clock stands at 3
```

The "still owed" line writes the act as you wrote it, as a pattern rather than a value already equalled — with the blank still unfilled, the test still to be passed, and the receipt rule still waiting for its inputs.

**Why the receipt is a rule of its own.** It need not be. The receipt obligation can be written directly under `HENCE`, with ``(Receipt `Ms Ng` Alice amount)`` inside it, as Step 1 did with a fixed figure, and the blank is carried in just the same. The house rule prefers a rule for the reason a lease defines a term once: in a real lease the same receipt is owed after several different payments, and a rule can be used from as many places as need it, where an obligation written out under one `HENCE` serves that one place. The next page uses the same device to hand a shrinking balance back to the same rule.

One more thing worth noticing while a fixed figure and a blank are both in view: they are written the _same_ way. Step 1's ``Pay Alice `Ms Ng` 1500`` requires that figure; this page's blank `amount` requires nothing, because it names nothing yet. There is no special spelling for "this value, exactly" any more, whether it sits on the whole act or on one figure inside it — a defined rent, a rule's input, and a blank all read the same: a name that refers to something requires it, and a name that refers to nothing is filled in from the event.

---

## Step 4: A Guarantor

Alice is a student. Her father, Mr Lim, signs the lease as guarantor: if Alice does not pay the rent, he will. Written in the first way a lawyer would read that sentence, Mr Lim's obligation arises only on Alice's default, and that is exactly what `LEST` says:

```l4
GIVETH A DEONTIC Actor Action
`rent, guaranteed by Mr Lim` MEANS
    PARTY  Alice
    MUST   (Pay Alice `Ms Ng` 1500)
    WITHIN 7
    HENCE  FULFILLED
    LEST   PARTY  `Mr Lim`
           MUST   (Pay `Mr Lim` `Ms Ng` 1500)
           WITHIN 14
           HENCE  FULFILLED
           LEST   BREACH BY `Mr Lim` BECAUSE "the guarantor did not pay the rent"
```

This is the same shape as the late fee in Step 2, with a different person in the second link. Alice pays, and Mr Lim is never called on:

```l4
#TRACE `rent, guaranteed by Mr Lim` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 5
```

```
Result:
  FULFILLED
```

Alice misses the seventh; Mr Lim pays on day 15:

```l4
#TRACE `rent, guaranteed by Mr Lim` AT 0 WITH
    (WAITUNTIL 8)
    PARTY `Mr Lim` DOES Pay `Mr Lim` `Ms Ng` 1500 AT 15
```

```
Result:
  FULFILLED
```

Now the case that shows what kind of guarantee this is. Mr Lim, being careful, pays on day 3, before Alice has missed anything:

```l4
#TRACE `rent, guaranteed by Mr Lim` AT 0 WITH
    PARTY `Mr Lim` DOES Pay `Mr Lim` `Ms Ng` 1500 AT 3
```

```
Result:
  PARTY Alice MUST Pay Alice `Ms Ng` 1500 WITHIN 4 HENCE FULFILLED LEST (PARTY `Mr Lim` MUST Pay `Mr Lim` `Ms Ng` 1500 WITHIN 14 HENCE FULFILLED LEST (BREACH BY `Mr Lim` BECAUSE "the guarantor did not pay the rent"))
  NOTE: the clock stands at 3
```

It did nothing. On day 3 the only obligation standing is Alice's, and Mr Lim's payment is not Alice paying, so it is passed over like the inspection was in [One Obligation](one-obligation.md). His obligation does not exist until hers has failed. That is the guarantee the civil codes call _simple_, and it comes with a right the lawyers call the benefit of discussion: go to the debtor first.

What if the first thing to happen after day 7 is Mr Lim paying, on day 20, with no earlier event in the list?

```l4
#TRACE `rent, guaranteed by Mr Lim` AT 0 WITH
    PARTY `Mr Lim` DOES Pay `Mr Lim` `Ms Ng` 1500 AT 20
```

```
Result:
  FULFILLED
```

His payment on day 20 is the event that reveals Alice's default, and it is then offered to the obligation that the default brings into being — his own — which it satisfies. Step 2's rule about the second clock is at work here: Mr Lim's fourteen days begin at day 7, the deadline Alice missed, and end on day 21, so his payment on day 20 is on time by one day. Had he paid on day 22 instead, the same payment would have revealed Alice's default _and_ his own, and the breach would be his. The day a deadline passed does not have to be written down for the clock to be right; this page's other examples do it with `WAITUNTIL` so that the miss is visible on the screen before the next thing happens.

And if neither of them pays, the breach is Mr Lim's, because the last obligation standing was his:

```l4
#TRACE `rent, guaranteed by Mr Lim` AT 0 WITH
    (WAITUNTIL 8)
    (WAITUNTIL 30)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY `Mr Lim`
    BECAUSE "the guarantor did not pay the rent"
    AT 21
```

---

## Step 5: The Same Guarantee, Read the Other Way

There is a second thing "Mr Lim guarantees the rent" can mean, and it is the commoner one in commercial practice: Ms Ng may go to either of them, from the first day, and whoever pays discharges the debt. Mr Lim is not a fallback; he is a second debtor. The civil codes call that guarantee _solidary_, and Singapore and English drafting reaches it by having the guarantor promise "as principal debtor".

In L4, that is a choice between two obligations that are both live at once, joined by `ROR` — an _or_ between obligations: any of these:

```l4
GIVETH A DEONTIC Actor Action
`rent, Alice or Mr Lim` MEANS
    (PARTY  Alice
     MUST   (Pay Alice `Ms Ng` 1500)
     WITHIN 7
     HENCE  FULFILLED
     LEST   BREACH BY Alice BECAUSE "the rent was not paid by the seventh day")
    ROR
    (PARTY  `Mr Lim`
     MUST   (Pay `Mr Lim` `Ms Ng` 1500)
     WITHIN 7
     HENCE  FULFILLED
     LEST   BREACH BY `Mr Lim` BECAUSE "the guarantor did not pay the rent")
```

Each side is a complete obligation in brackets, and the two run against the same list of events at the same time. The whole is fulfilled as soon as either side is. Set the two guarantees side by side and the difference is one word: **the `LEST` of Step 4 has become the `ROR` of Step 5.** Two smaller things follow from it: Alice's link now ends with its own `LEST BREACH`, since nothing hangs off it any more; and Mr Lim's clock is now the same seven days as hers, since he is bound from day one and not from her default. That one word is the difference between a guarantor who pays only after the tenant's default and one whom the landlord may pursue first, and it is worth checking, in any guarantee you encode, which of the two the source text actually says.

Mr Lim pays on day 3, and this time it settles everything:

```l4
#TRACE `rent, Alice or Mr Lim` AT 0 WITH
    PARTY `Mr Lim` DOES Pay `Mr Lim` `Ms Ng` 1500 AT 3
```

```
Result:
  FULFILLED
```

Alice paying on day 5 settles it just the same. With nothing paid yet, both obligations stand, and the screen shows them joined by `ROR`:

```l4
#TRACE `rent, Alice or Mr Lim` AT 0 WITH
    (WAITUNTIL 3)
```

```
Result:
  (PARTY Alice MUST Pay Alice `Ms Ng` 1500 WITHIN 4 HENCE FULFILLED LEST (BREACH BY Alice BECAUSE "the rent was not paid by the seventh day")) ROR PARTY `Mr Lim` MUST Pay `Mr Lim` `Ms Ng` 1500 WITHIN 4 HENCE FULFILLED LEST (BREACH BY `Mr Lim` BECAUSE "the guarantor did not pay the rent")
  NOTE: the clock stands at 3
```

(The screen joins a "still owed" line with the word the rule used, `ROR` here and `RAND` in [Several Parties](several-parties.md). The members of an `EVERY` that are still owed are joined with `RAND` too, because an `EVERY` asks for all of its members, as `RAND` does. A side that is itself a `RAND` or an `ROR` is put in brackets, except a run of the same word, which stays bare: `A RAND B RAND C`. An obligation that another side follows is in brackets too, so that its `HENCE` and `LEST` are not read as taking in what comes after it.)

And if neither pays by the seventh:

```l4
#TRACE `rent, Alice or Mr Lim` AT 0 WITH
    (WAITUNTIL 8)
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY Alice BECAUSE "the rent was not paid by the seventh day" AT 7
    BY `Mr Lim` BECAUSE "the guarantor did not pay the rent" AT 7
```

Both of them failed, and the screen names both, in the order the rule wrote them, each with the reason from their own side. A choice between obligations is only broken when every one of its sides is lost; when that happens the breach names the sides that failed last, here both, since both had seven days, with one line per side — whom, and why — so you do not have to guess whose reason you are reading. A side that failed earlier, while another could still be performed, is not named: it was a choice nobody took. [Several Parties](several-parties.md) comes back to this, because it matters more when there are three flatmates than when there is one guarantor.

Both sides here are a `MUST`. If one side of your "or" is a `MAY`, read [When the Text Says Or](when-the-text-says-or.md) before you write `ROR`.

---

## Step 6: Counting From Somewhere Else

Every `WITHIN` so far has counted from the moment its obligation arose: the receipt's five days from the payment, the late fee's fourteen from the missed deadline. Leases often count from a different point. "The landlord will issue a receipt within five days of the rent falling due" does not care when Alice actually paid; it cares about the seventh.

Say where to count from with `OF`:

```l4
GIVETH A DEONTIC Actor Action
`rent, receipt counted from the due date` MEANS
    PARTY  Alice
    MUST   (Pay Alice `Ms Ng` 1500)
    WITHIN 7
    HENCE  PARTY  `Ms Ng`
           MUST   (Receipt `Ms Ng` Alice 1500)
           WITHIN 5 OF THE DEADLINE
```

`THE DEADLINE` is the deadline of the obligation this one follows — Alice's seventh — so the receipt is due on day 12 whether Alice pays on day 2 or day 6. Alice pays on day 2 and Ms Ng issues the receipt on day 11:

```l4
#TRACE `rent, receipt counted from the due date` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 2
    PARTY `Ms Ng` DOES Receipt `Ms Ng` Alice 1500 AT 11
```

```
Result:
  FULFILLED
```

Written as a plain `WITHIN 5`, the same trace would be a breach: five days from the payment on day 2 is day 7, and day 11 is late.

There are three points to count from, all of them positions in the life of the obligation this one follows:

| write             | counts from                                                           |
| ----------------- | --------------------------------------------------------------------- |
| `OF THE JOIN`     | the moment the earlier obligation was met — what a plain `HENCE` does |
| `OF THE DEADLINE` | the earlier obligation's own deadline                                 |
| `OF THE ARMING`   | the moment the earlier obligation arose                               |

and `OF` can also take a date, when the lease names one. An anchor has to have something to be the position of, so `OF THE JOIN` at the top of a rule, with no earlier obligation, is refused with a message saying why. The [WITHIN reference](../../reference/regulative/consequences.md#within) has the rest, including the forms that are refused.

**A window that opens later.** Some duties may not be performed _too early_ either. When the last month's rent is paid, the deposit comes back — but not in the first fourteen days, which is when the landlord inspects the flat, and within sixteen days after that:

```l4
GIVETH A DEONTIC Actor Action
`last month's rent, then the deposit back` MEANS
    PARTY  Alice
    MUST   (Pay Alice `Ms Ng` 1500)
    WITHIN 7
    HENCE  PARTY  `Ms Ng`
           MUST   (Pay `Ms Ng` Alice 500)
           AFTER  14
           WITHIN 16
```

`AFTER 14` opens the window fourteen days after the rent is paid, and `WITHIN 16` closes it sixteen days after _that_ — the second number counts from where the first one left off. Alice pays on day 2, so the window is day 16 to day 32. Ms Ng, keen to be done with it, refunds on day 5:

```l4
#TRACE `last month's rent, then the deposit back` AT 0 WITH
    PARTY Alice DOES Pay Alice `Ms Ng` 1500 AT 2
    PARTY `Ms Ng` DOES Pay `Ms Ng` Alice 500 AT 5
```

```
Result:
  PARTY `Ms Ng` MUST Pay `Ms Ng` Alice 500 AFTER 11 WITHIN 16 HENCE FULFILLED
  NOTE: the clock stands at 5
Notes:
  PARTY `Ms Ng` did Pay `Ms Ng` Alice 500 at 5, before the window opened at 16: the act does not count as performance. The obligation stays live, with its deadline untouched (the window closes at 32), and may be performed once the window is open. (EVERY-EACH-QUANTIFIER-SPEC section 5.1.2, R-X6.)
```

An act before the window opens does not count. It is not a breach either — the duty is simply still owed — and the run says so in a `Notes:` line, because an act that quietly counts for nothing is exactly the kind of thing a reader needs told. Refunding on day 20 instead is inside the window, and the result is `FULFILLED`.

If the lease measures both edges from the same point — "no sooner than fourteen days and no later than thirty days after payment" — say so with `OF`: `AFTER 14 WITHIN 30 OF THE JOIN` is the same day-16-to-day-32 window, written the way that lease writes it. The [AFTER reference](../../reference/regulative/AFTER.md) explains why the plain form counts the second number from the first.

---

## Reading the Screen for a Chain

The three things the screen can say are the same as for one obligation, but they now say something about a chain, and it is worth being exact:

| The screen says                                | For a chain, it means                                                                                                                                                       |
| ---------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `FULFILLED`                                    | the whole chain reached a `FULFILLED`, by whatever route: paid on time, or paid late with the fee, or paid by the guarantor                                                 |
| `DEONTIC BREACHED:` and then who, why and when | some link ended in `BREACH`; the `BY` and the `BECAUSE` are the ones written against that link, so they tell you which link it was, and the `AT` is the instant it was lost |
| an obligation, written out                     | the link the chain has reached, and nothing about the links before it; its `WITHIN` is what is left of its own window                                                       |

---

## What You Learned

- **`HENCE` and `LEST` can each name another obligation.** A lease is a chain of them, and every chain ends at a `FULFILLED` or a `BREACH`.
- **The next clock starts where the previous link ended**: for `HENCE`, at the act that discharged it; for `LEST`, at the deadline that was missed — not at the later event that brought the miss to light. Step 6 shows how to count from somewhere else.
- **An act can accept any amount**: leave the amount as a blank, test it with `PROVIDED`, and hand it on to a rule that gives the next obligation, so that the same obligation can be used from more than one place.
- **A named figure and a literal figure are required the same way.** A name in an act requires the value it names, whether that name sits on the whole act or on one figure inside it; there is no special keyword for it any more.
- **Two guarantees, one word apart.** A guarantor who pays only after the tenant's default is a `LEST`. A guarantor the landlord may go to first is a `ROR`. Which one the source text says is a question of law, and the encoding has to answer it.
- **A choice is broken only when every side is lost**, and the screen then names everyone who failed, one line each, with each side's own reason.
- **`OF` says where a deadline counts from** — `THE JOIN`, `THE DEADLINE` or `THE ARMING` of the obligation this one follows, or a date. **`AFTER` opens a window late**, and the `WITHIN` after it counts from the opening; an act before the window opens counts for nothing, and the run says so.

---

## Next Steps

- [How a Contract Ends](how-a-contract-ends.md) — a last day, a month's notice, or a rent that did not come, and what is still owed afterwards
- [Keeping Something So](keeping-something-so.md) — the tenant keeps the flat insured: a duty that no single act fulfils
- [Several Parties](several-parties.md) — three flatmates and one rent: all of these, any of these, one pays and the other repays, and paying in instalments
- [The Regulative Layer, Whole](../../concepts/legal-modeling/regulative-layer-whole.md) — the five separate ideas and how they fit
- [Regulative Rules](../../concepts/legal-modeling/regulative-rules.md) — reparation clauses, recursive obligations, and the rest of the reference-style account
- [`BECAUSE`](../../reference/regulative/BECAUSE.md) — the forms of `BREACH`, and what to write after it
- [`AFTER`](../../reference/regulative/AFTER.md) — windows that open late, and the two ways to measure their edges
