# Deadlines and consequences

[PARTY, MUST, MAY, SHANT](PARTY.md) covers who must do what.
This page covers the rest of a rule: how long the party has, what follows, and how rules combine.

```text
PARTY party
MUST action PROVIDED condition
WITHIN deadline
HENCE rule-if-complied
LEST rule-if-not
```

**Example file:** [deontic-example.l4](deontic-example.l4)

## WITHIN

`WITHIN` says how long the party has to act.

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF `confirm order`, deliver

GIVETH A DEONTIC Party Action
`order and delivery` MEANS
  PARTY Buyer
  MUST `confirm order`
  WITHIN 30
  HENCE
    PARTY Seller
    MUST deliver
    WITHIN 5
    HENCE FULFILLED
    LEST BREACH BY Seller BECAUSE "late delivery"

#TRACE `order and delivery` AT 0 WITH
  PARTY Buyer DOES `confirm order` AT 10
  PARTY Seller DOES deliver AT 14
```

The buyer confirms on day 10, so the seller must deliver by day 15.

### Start of a deadline

| The rule comes after         | Its time counts from                            |
| ---------------------------- | ----------------------------------------------- |
| nothing: it is the first one | the start time of the `#TRACE`                  |
| an action                    | the time of that action                         |
| a deadline that passed       | that deadline, even if it is only noticed later |

For example, a payment is due on day 30, and `LEST` gives 14 more days.
The last day is then day 44, whether the missed payment is noticed on day 31 or on day 40.

### Time and units

- The number has no unit. Use days, hours or business days, as long as the events use the same.
- An action exactly on the deadline is in time.
- A rule without `WITHIN` has no deadline and waits as long as it takes.
- Time only moves when there is an event. To let a deadline pass with nobody acting, use [WAITUNTIL](EVENT.md#waituntil).
- A late action can still count for the rule after `LEST`, if it is in time for that one.
- A deadline cannot be a fixed date, such as 1 January 2026. To count from an event, put the rule after the `HENCE` of the rule for that event, as in the example.
- A `WITHIN` below zero is a deadline that has already passed, as [the next section](#a-rule-that-starts-after-its-deadline) says.
- In a result, `WITHIN` shows the time that is left.

### A rule that starts after its deadline

A `WITHIN` can work out below zero, so that the deadline has passed before the rule starts.
The rule fails at its deadline, or at the moment it started if that is later.
So a rule that starts after its deadline fails when it starts, even when an event dated before the start shows the miss first.
A performance dated before the start still fulfils it.
The rule after its `LEST` counts from the moment of failure.

Alice's rule below starts on day 10 with a deadline of day 0, so it fails on day 10.
Bob's rule counts from day 10 and gives him until day 13.
In the first `#TRACE`, his delivery on day 12 is in time, and the contract is fulfilled.
In the second, Bob's act on day -5 comes first and changes nothing: the delivery on day 12 is still in time.

```l4
DECLARE Person IS ONE OF Alice, Bob
DECLARE Action IS ONE OF pay, deliver

GIVETH A DEONTIC Person Action
`late start` MEANS
  PARTY Alice
  MUST pay
  WITHIN -10
  LEST PARTY Bob MUST deliver WITHIN 3

#TRACE `late start` AT 10 WITH
  PARTY Bob DOES deliver AT 12

#TRACE `late start` AT 10 WITH
  PARTY Bob DOES deliver AT -5
  PARTY Bob DOES deliver AT 12
```

Before 26 December 2026 the second `#TRACE` was a breach: Alice's rule counted from its deadline, day 0, so that Bob's delivery on day 12 was late.
A rule like this with no `LEST` ends in a breach that says when the rule started: see [A breach that came to light before it took effect](#a-breach-that-came-to-light-before-it-took-effect).

## HENCE and LEST

`HENCE` says what follows when the rule is complied with, and `LEST` what follows when it is not.
Each can be `FULFILLED`, `BREACH` or another rule.

```l4
DECLARE Party IS ONE OF Borrower
DECLARE Action IS ONE OF pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`payment with penalty` MEANS
  PARTY Borrower
  MUST pay 1000
  WITHIN 30
  HENCE FULFILLED
  LEST
    PARTY Borrower
    MUST pay 1100
    WITHIN 15
    LEST BREACH
```

A borrower who misses day 30 can still pay 1100 by day 45.
After that, the borrower is in breach.

What counts as complying depends on the modal, and so does what happens if you leave a branch out:

| Modal              | `HENCE` follows when                   | `LEST` follows when            | Without `HENCE` | Without `LEST` |
| ------------------ | -------------------------------------- | ------------------------------ | --------------- | -------------- |
| `MUST`             | the action is taken in time            | the deadline passes without it | `FULFILLED`     | `BREACH`       |
| `MAY`              | the action is taken in time            | the deadline passes without it | `FULFILLED`     | `FULFILLED`    |
| `SHANT / MUST NOT` | the deadline passes without the action | the action is taken            | `FULFILLED`     | `BREACH`       |
| `DO`               | the action is taken in time            | the deadline passes without it | `FULFILLED`     | `BREACH`       |

### Nested rules

When one rule sits inside another, line up each `HENCE` and `LEST` with the rule it belongs to:

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  deliver
  pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`sale with a late fee` MEANS
  PARTY Seller
  MUST deliver
  WITHIN 3
  HENCE
    PARTY Buyer
    MUST pay 100
    WITHIN 7
    LEST
      PARTY Buyer
      MUST pay 120
      WITHIN 14
  LEST BREACH BY Seller
```

The last `LEST` lines up with the seller's rule, so a seller who does not deliver is in breach.
The `LEST` above it lines up with the buyer's rule, so a buyer who pays late owes 120.

- If the layout is not clear, put the inner rule in brackets: `HENCE (PARTY Buyer MUST pay 100 WITHIN 7)`.
- A `HENCE` or `LEST` that lines up with neither rule goes to the inner one, or to the outer one if it is left of both.
- A `WITHIN` after an inner rule always belongs to the inner rule.
- A rule has at most one `HENCE` and one `LEST`, in that order, and both are indented further than the rule's name. Anything else is [an error](../errors/README.md#a-hence-or-lest-that-no-rule-can-take).

## FULFILLED and BREACH

These are the two ways a contract can end.
`FULFILLED` means that nothing more is owed.
`BREACH` means that a party failed and no other rule took over.

```text
LEST BREACH
LEST BREACH BY party
LEST BREACH BECAUSE reason
LEST BREACH BY party BECAUSE reason
```

`BY` names the party in breach, and [BECAUSE](BECAUSE.md) gives the reason, a STRING.

Use `FULFILLED` also when no duty arises: ``IF NOT `conditions are met` THEN FULFILLED ELSE PARTY …``.

## PROVIDED

`PROVIDED` adds a condition to the action.
An action that does not meet it does not count.

```l4
DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF `pay invoice` HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`minimum payment` MEANS
  PARTY Buyer
  MUST `pay invoice` amount PROVIDED amount >= 100
  WITHIN 30

#TRACE `minimum payment` AT 0 WITH
  PARTY Buyer DOES `pay invoice` 50 AT 5
  PARTY Buyer DOES `pay invoice` 150 AT 6
```

The payment of 50 does not count. The payment of 150 fulfils the rule.

## A name in an action

An event counts only if it fits the action in the rule.
What fits depends on what you write after the action's name:

| You write                                           | What fits                                                       |
| --------------------------------------------------- | --------------------------------------------------------------- |
| a value: `payment 1000`                             | only that value                                                 |
| a name that already has a value: `payment price`    | only the value of `price`                                       |
| a calculation or a field: `payment (price PLUS 50)` | only the result. Put it in brackets                             |
| a name that nothing else uses: `payment amount`     | any value. You can use the name in `PROVIDED` and after `HENCE` |

```l4
DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF payment HAS amount IS A NUMBER

GIVEN price IS A NUMBER
GIVETH A DEONTIC Party Action
`pay the price` price MEANS
  PARTY Buyer
  MUST payment price
  WITHIN 10

#TRACE `pay the price` 100 AT 0 WITH
  PARTY Buyer DOES payment 99 AT 1
  PARTY Buyer DOES payment 100 AT 2
```

The price is 100, so the payment of 99 does not count and the payment of 100 does.

`l4 check` helps when a name could be read in another way:

- It adds [a note](../errors/README.md#a-name-in-an-action-refers-to-something-in-scope) when a name refers to a value defined in the file or imported. If you meant any value, choose another name.
- It gives [an error](../errors/README.md#a-function-named-in-an-action) when the name is a function. With `IMPORT prelude`, that includes `sum`, `count`, `max` and `id`.
- It gives an error when an input of the rule and a definition in the file share a name. Rename one of them.

### EXACTLY (deprecated)

Older files write `payment (EXACTLY price)`.
It means the same as `payment price`, and `l4 check` warns about it.
[EXACTLY is deprecated](../errors/README.md#exactly-is-deprecated) shows what to write instead.

## RAND and ROR

`RAND` and `ROR` combine rules that run at the same time.

|            | Fulfilled         | Breached          |
| ---------- | ----------------- | ----------------- |
| `A RAND B` | when both are     | as soon as one is |
| `A ROR B`  | as soon as one is | when both are     |

```l4
DECLARE Party IS ONE OF Seller
DECLARE Action IS ONE OF ship, `arrange pickup`

GIVETH A DEONTIC Party Action
`either way of delivering` MEANS
     (PARTY Seller MUST ship WITHIN 14)
  ROR
     (PARTY Seller MUST `arrange pickup` WITHIN 7)

#TRACE `either way of delivering` AT 0 WITH
  WAITUNTIL 2
```

- Put each rule in brackets, also after `HENCE` or `LEST`.
- `RAND` goes before `ROR`: `A ROR B RAND C` means `A ROR (B RAND C)`.
- When both sides are breached, the result names one breach. `RAND` names the failure that took effect first, and `ROR` the one that took effect last. When both took effect together, the one that came to light first is named, and if both came to light together, the left side. [Which breach a RAND or ROR names](#which-breach-a-rand-or-ror-names) has examples.

### Open duties

If the events end before a combination is decided, the result shows the duties that are still open.
They are joined by `AND` for `RAND`, and by `OR` for `ROR`.
On day 2 of the example, both ways of delivering are open:

```text
(PARTY Seller MUST ship WITHIN 12 HENCE FULFILLED) OR PARTY Seller MUST `arrange pickup` WITHIN 5 HENCE FULFILLED
```

The duties can be in another order than in the rule, and the same duty can appear more than once.
For a list that is easier to read, see [Tracking regulative state](lts-list.md).

### Repeating rules

A rule can start itself again with a new input, for example for a monthly payment:

```l4
DECLARE Party IS ONE OF Tenant
DECLARE Action IS ONE OF `pay rent for month` HAS month IS A NUMBER

GIVEN month IS A NUMBER
GIVETH A DEONTIC Party Action
`rent from month` month MEANS
  IF month > 12
  THEN FULFILLED
  ELSE
    PARTY Tenant
    MUST `pay rent for month` month
    WITHIN 30
    HENCE `rent from month` (month + 1)

#TRACE `rent from month` 1 AT 0 WITH
  PARTY Tenant DOES `pay rent for month` 1 AT 20
```

- A rule that restarts itself after a missed deadline needs a `WITHIN` above 0. Otherwise L4 stops with an error that says the chain "has stalled".
- Choose a unit of time that keeps the number of missed deadlines in the thousands, such as days instead of seconds. With millions, L4 can stop with a [stack overflow error](../errors/README.md#infinite-loop-detected).
- When several rules restart each other with `RAND` or `ROR`, work out the next input the same way in all of them, such as `month + 1`. For a longer calculation, define one function and use it in every rule. Otherwise L4 can list the same duty many times, and a long `#TRACE` becomes slow.
- The same happens when one of those rules uses `RAND` and another `ROR`. There is no way around that yet.

## When a breach happened

A breach has two moments: when it took effect, and when it came to light.

| The breach is                    | It took effect at                                             |
| -------------------------------- | ------------------------------------------------------------- |
| a missed deadline                | the deadline, or the moment the rule started if that is later |
| a broken `SHANT`                 | the act that broke it                                         |
| a `BREACH` after `LEST`          | the moment the rule before it failed                          |
| a `BREACH` after `HENCE`         | the moment the rule before it was complied with               |
| a `BREACH` in the rule you trace | the start of the `#TRACE`                                     |

It came to light at the time of the event that showed it.
L4 learns that a deadline has passed from an event stamped after it.
So a deadline of 5 that no event shows until day 10 took effect on day 5, and came to light on day 10.

A result says when a missed deadline came to light, as the `at` under the event that showed it.
Both deadlines of this example are 5, and one event at 10 shows both missed:

```l4
DECLARE Party IS ONE OF P, Q
DECLARE Action IS ONE OF x, y

GIVETH A DEONTIC Party Action
`both due at 5` MEANS (PARTY P MUST x WITHIN 5) RAND (PARTY Q MUST y WITHIN 5)

#TRACE `both due at 5` AT 0 WITH
  WAITUNTIL 10
```

It prints:

```text
DEONTIC BREACHED:
  party
    NEVERMATCHESPARTY
  who did action
    NEVERMATCHESACT
  at
    10
  surpassed the deadline of party
    P
  who had to do obligatory action
    MUST x
  before their deadline, which was at
    5
```

Both failures took effect on day 5, and came to light together on day 10, so the result is the breach of the left side, P.
Written the other way round, the result is Q's.
`NEVERMATCHESPARTY` and `NEVERMATCHESACT` are how a `WAITUNTIL` event prints.

### A breach that came to light before it took effect

A rule that [starts after its deadline](#a-rule-that-starts-after-its-deadline) fails when it starts.
An event stamped before the rule started can show that it missed its deadline.
The breach then came to light before it took effect.

Here Alice's rule starts on day 10 with a deadline of day 0, and an event on day 5 shows the miss:

```l4
DECLARE Person IS ONE OF Alice
DECLARE Action IS ONE OF pay

GIVETH A DEONTIC Person Action
`pay at once` MEANS PARTY Alice MUST pay WITHIN -10

#TRACE `pay at once` AT 10 WITH
  WAITUNTIL 5
```

It prints:

```text
DEONTIC BREACHED:
  party
    NEVERMATCHESPARTY
  who did action
    NEVERMATCHESACT
  at
    5
  surpassed the deadline of party
    Alice
  who had to do obligatory action
    MUST pay
  before their deadline, which was at
    0
  but was only entered at, and so failed at
    10
```

The breach came to light on day 5, and took effect on day 10, when the rule started.
The last two lines say so.

### Which breach a RAND or ROR names

When both sides of a `RAND` are breached, or every alternative of an `ROR`, the result is one breach.

- A `RAND` is lost when its first side fails, so it took effect at the earlier moment.
- An `ROR` is lost when its last alternative fails, so it took effect at the later moment.
- The result is the breach of the side that fixes that moment.
- When both sides took effect at the same moment, the one that came to light first is named.
- Of two failures that came to light together, the left one is named, for a `RAND` and for an `ROR`. One that came to light later is named only if it took effect earlier.
- A `BREACH` written after `LEST` comes to light when the rule before it fails, not at the event that showed that failure. For a rule that started after its deadline, that is the moment it started.
- A `RAND` or `ROR` inside another is worked out first.

In this example P misses day 1, Q day 10 and R day 5, and one event on day 12 shows all three:

```l4
DECLARE Party IS ONE OF P, Q, R
DECLARE Action IS ONE OF x, y, z

GIVETH A DEONTIC Party Action
`three duties` MEANS
  ((PARTY P MUST x WITHIN 1) ROR (PARTY Q MUST y WITHIN 10))
    RAND (PARTY R MUST z WITHIN 5)

#TRACE `three duties` AT 0 WITH
  WAITUNTIL 12
```

The `ROR` is lost on day 10, when Q's deadline passes.
P's miss on day 1 loses nothing while Q can still act.
The `RAND` is lost on day 5, when R's deadline passes, which is before day 10.
So the result is R's breach:

```text
DEONTIC BREACHED:
  party
    NEVERMATCHESPARTY
  who did action
    NEVERMATCHESACT
  at
    12
  surpassed the deadline of party
    R
  who had to do obligatory action
    MUST z
  before their deadline, which was at
    5
```

Two failures can take effect together and come to light at different times.
Here the tenant's and the landlord's rules both start on day 10, after their deadlines of day 0 and day 8, so both fail on day 10.
The event on day 5 shows that the tenant missed, and the event on day 20 that the landlord did:

```l4
DECLARE Person IS ONE OF Tenant, Landlord
DECLARE Action IS ONE OF `give notice`, `inspect the flat`

GIVEN `days left` IS A NUMBER
GIVETH A DEONTIC Person Action
`move out` `days left` MEANS
  (PARTY Tenant MUST `give notice` WITHIN `days left`)
  RAND
  (PARTY Landlord MUST `inspect the flat` WITHIN `days left` + 8 LEST BREACH BY Landlord BECAUSE "no inspection")

-- one run to day 5
#TRACE `move out` (0 - 10) AT 10 WITH
  WAITUNTIL 5

-- one run to day 20
#TRACE `move out` (0 - 10) AT 10 WITH
  WAITUNTIL 5
  WAITUNTIL 20

-- the run to day 5, stepped on to day 20
GIVETH A DEONTIC Person Action
`after day 5` MEANS EVALTRACE (`move out` (0 - 10)) 10 (LIST WAITUNTIL 5)

#EVAL EVALTRACE `after day 5` 5 (LIST WAITUNTIL 20)
```

The tenant's failure came to light first, so it is the result in all three runs, however the two rules are written.

A `BREACH` that a rule declares is named as it is written, and it took effect at the moment that its `HENCE` or `LEST` counts from.
Here Alice's deadline is day 8, and Bob's is day 2, with a `BREACH` after it:

```l4
DECLARE Person IS ONE OF Alice, Bob
DECLARE Action IS ONE OF x, y

GIVETH A DEONTIC Person Action
`alice and bob` MEANS
  (PARTY Alice MUST x WITHIN 8)
  RAND
  (PARTY Bob MUST y WITHIN 2 LEST BREACH BY Bob BECAUSE "late")

#TRACE `alice and bob` AT 0 WITH
  WAITUNTIL 10
```

Bob's `BREACH` took effect on day 2, when his deadline passed, so it is the result.
Alice's deadline on day 8 does not matter:

```text
DEONTIC BREACHED:
  BREACH
  BY Bob
  BECAUSE "late"
```

### A limit: a `RAND` that holds an `ROR`

In one case, a run that stops early and the same run continued name different breaches.
It needs a `RAND` with an `ROR` as one operand, and the `ROR` has lost one alternative and still has another open.
The other operand of the `RAND` fails at a moment when the `ROR` can still fail, and the result of a `RAND` that is breached on one side does not wait for the `ROR`.
A later event can end the `ROR` at that same moment.
The alternative of the `ROR` that came to light first is then named, if it came to light before the other operand's failure, or together with it and to its left.
A run that stops before that event names the other operand, and so does a run stepped on with `EVALTRACE` (see [DEONTIC](DEONTIC.md#evaluation)).

In this example, all three rules start on day 10, after their deadlines of day 5 (Alice), day 2 (Bob) and day 8 (Carol), so each fails on day 10.
The event on day 4 shows that Bob missed, and the event on day 6 that Alice did.
Carol, the other alternative of the `ROR`, is shown missed only on day 20:

```l4
DECLARE Person IS ONE OF Alice, Bob, Carol
DECLARE Action IS ONE OF x, y, z

GIVETH A DEONTIC Person Action
`three rules` MEANS
  (PARTY Alice MUST x WITHIN -5)
    RAND
      ((PARTY Bob MUST y WITHIN -8) ROR (PARTY Carol MUST z WITHIN -2))

-- the run to day 6
#TRACE `three rules` AT 10 WITH
  WAITUNTIL 4
  WAITUNTIL 6

-- the run to day 20
#TRACE `three rules` AT 10 WITH
  WAITUNTIL 4
  WAITUNTIL 6
  WAITUNTIL 20

-- the run to day 6, stepped on to day 20
GIVETH A DEONTIC Person Action
`after day 6` MEANS EVALTRACE `three rules` 10 (LIST WAITUNTIL 4, WAITUNTIL 6)

#EVAL EVALTRACE `after day 6` 6 (LIST WAITUNTIL 20)
```

| The events                                 | The result names       |
| ------------------------------------------ | ---------------------- |
| day 4 and day 6                            | Alice, who did not `x` |
| day 4, day 6 and day 20, in one run        | Bob, who did not `y`   |
| day 4 and day 6, then stepped on to day 20 | Alice, who did not `x` |

The examples of this section and of the one on a rule that starts after its deadline are in [one file](breach-dating-example.l4).

## Related pages

- [Regulative rules](README.md): the parts of a rule and `#TRACE`
- [Tracking regulative state](lts-list.md): what is owed after the events so far
- [DEONTIC](DEONTIC.md): the type of rules, and how they are evaluated
- [How obligations unfold](../../concepts/legal-modeling/regulative-rules.md): the model behind deadlines and events
