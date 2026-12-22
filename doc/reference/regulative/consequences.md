# Deadlines and consequences

A regulative rule says who must, may or must not act (see [PARTY, MUST, MAY, SHANT](PARTY.md)). This page covers the rest of the rule: the deadline (`WITHIN`), what follows (`HENCE`, `LEST`), how the action is matched (`PROVIDED`, `EXACTLY`), the end states (`FULFILLED`, `BREACH`), and rules that run side by side (`RAND`, `ROR`).

```text
PARTY party
MUST action PROVIDED condition
WITHIN deadline
HENCE rule-if-complied
LEST rule-if-not
```

**Example file:** [deontic-example.l4](deontic-example.l4)

## WITHIN

`WITHIN` gives the time the party has to act, as a NUMBER on the same timeline as the events in a `#TRACE`.
The timeline has no fixed unit: days, hours or business days all work, as long as the deadlines and the event times use the same one.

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

- A deadline counts from the moment its rule starts: the start time for the first rule, the event that completed the rule before it after `HENCE`, and the moment the rule before it failed after `LEST`. Above, the buyer confirms at 10, so the seller must deliver by 15.
- An event exactly at the deadline is in time.
- A rule that misses its deadline fails at that deadline, even if L4 only finds out later. With `MUST pay 1000 WITHIN 30 LEST (MUST pay 1100 WITHIN 14)`, the 1100 is due by 44, and paying it at 40 fulfils the rule even if that is the first event recorded.
- A prohibition that is broken fails when the action is taken, so its `LEST` counts from then.
- L4 finds that a deadline has passed when it reads a later event, or a `WAITUNTIL` (see [EVENT](EVENT.md)).
- In a result, `WITHIN` shows the time left: after an event at 12, a `WITHIN 14` that started at 0 has 2 left.
- Deadlines are relative. There is no absolute date such as "by 1 January 2026", and no `WITHIN 5 days OF event`: to count from an event, put the rule after the `HENCE` of the rule for that event, as above.
- A rule without `WITHIN` has no deadline. It waits for its action however long it takes, and time alone never takes it to `LEST`.
- A rule that starts itself again after `LEST` needs a `WITHIN` above 0. Otherwise L4 stops with "A chain of HENCE or LEST continuations has stalled".

## HENCE and LEST

`HENCE` names what follows when the rule is complied with, and `LEST` what follows when it is not.
Each can be `FULFILLED`, `BREACH`, or another rule, so rules chain into a contract.
A `LEST` that is another rule expresses a remedy, such as a penalty or a grace period:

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

Which branch is taken, and what is used when it is left out, depends on the modal:

| Modal              | `HENCE` is taken when                  | `LEST` is taken when           | `HENCE` default | `LEST` default |
| ------------------ | -------------------------------------- | ------------------------------ | --------------- | -------------- |
| `MUST`             | the action is taken in time            | the deadline passes without it | `FULFILLED`     | `BREACH`       |
| `MAY`              | the action is taken in time            | the deadline passes without it | `FULFILLED`     | `FULFILLED`    |
| `SHANT / MUST NOT` | the deadline passes without the action | the action is taken            | `FULFILLED`     | `BREACH`       |
| `DO`               | the action is taken in time            | the deadline passes without it | `FULFILLED`     | `BREACH`       |

For a prohibition the polarity flips: the deadline passing quietly is the good outcome. `HENCE` always names the outcome the rule wants, and `LEST` the one it does not.

Not using a permission is not a breach unless you make it one: a `LEST BREACH` after a `MAY` breaches when the permission goes unused.

### Which rule a HENCE or LEST belongs to

A rule has no closing word, so after a nested rule, a `HENCE` or `LEST` on a line of its own belongs to the rule whose clauses (`MUST`, `WITHIN`, `HENCE`, `LEST`) it lines up with:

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

The last `LEST` lines up with the Seller's clauses, so a Seller who does not deliver is in breach. The `LEST` above it lines up with the Buyer's, so a Buyer who pays late owes 120.

| Where the `HENCE` or `LEST` is (the first row that fits) | It belongs to     |
| -------------------------------------------------------- | ----------------- |
| on the nested rule's own line                            | the nested rule   |
| at the nested rule's clauses                             | the nested rule   |
| at the outer rule's clauses                              | the outer rule    |
| right of either rule's clauses                           | the nested rule   |
| at or left of the column where the definition starts     | no rule: an error |
| left of both rules' clauses                              | the outer rule    |

- With rules nested deeper, each rule is compared only with the rule one level out. Brackets always end a rule: `HENCE (PARTY Buyer MUST pay 100 WITHIN 7)`. Use them when the two rules' clauses share a column, or when the layout is not clear.
- A `WITHIN` after a nested rule is the nested rule's, whatever its column.
- A `HENCE` or `LEST` for a rule that already has one (or a `HENCE` after its `LEST`) is an error. L4 does not give it to another rule. See [A HENCE or LEST that no rule can take](../errors/README.md#a-hence-or-lest-that-no-rule-can-take).
- When rules are combined with `RAND` or `ROR` under a `HENCE` or `LEST`, put each one in brackets, as in [RAND and ROR](#rand-and-ror).

## FULFILLED and BREACH

`FULFILLED` and `BREACH` are the two end states. `FULFILLED` means nothing more is owed; `BREACH` means a party failed and nothing absorbed the failure.

```text
LEST BREACH
LEST BREACH BY party
LEST BREACH BECAUSE reason
LEST BREACH BY party BECAUSE reason
```

`BY` names the party in breach and [BECAUSE](BECAUSE.md) gives the reason, a STRING.
`FULFILLED` is also the natural result for a case where no duty arises: ``IF NOT `conditions are met` THEN FULFILLED ELSE PARTY …``.

## PROVIDED

`PROVIDED` adds a condition to the action. An event first has to match the action; then the condition is evaluated, with the names the action bound. If it is FALSE, the event does not count and the next one is tried.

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

The payment of 50 does not count; the payment of 150 fulfils the rule. Without `PROVIDED`, the condition is TRUE.

## EXACTLY

The action after the modal is a pattern, as in a [CONSIDER](../control-flow/CONSIDER.md):

- a value, such as `pay 1000` or `deliver "goods"`, matches only that value;
- a name, such as `pay amount`, matches anything and binds the name for `PROVIDED` and for the rules after `HENCE` and `LEST`. This holds even when a name with that spelling is already defined: with `GIVEN price IS A NUMBER`, `MUST pay price` matches a payment of any amount.

`EXACTLY` turns an expression into a value to match. Use it to compare with an input or another defined value:

```l4
DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF payment HAS amount IS A NUMBER

GIVEN price IS A NUMBER
GIVETH A DEONTIC Party Action
`pay the price` price MEANS
  PARTY Buyer
  MUST payment (EXACTLY price)
  WITHIN 10
```

`EXACTLY` can also come before the whole action: `MUST EXACTLY payment price`.

When the action has several arguments, put an `EXACTLY` on one of them in parentheses.
`EXACTLY` takes everything to its right, so `MUST transfer EXACTLY 100 recipient` reads as one expression and does not type-check; write `MUST transfer (EXACTLY 100) recipient`.
An action with one argument needs no parentheses: `MUST pay EXACTLY 100`.

## RAND and ROR

`RAND` and `ROR` combine two rules that run at the same time, on the same events.

- `A RAND B` is fulfilled when both are fulfilled, and breached as soon as either is breached.
- `A ROR B` is fulfilled as soon as either is fulfilled, and breached only when both are breached.

When both sides are breached, the result shows one of the two breaches, usually the left side for `RAND` and the right side for `ROR`.

```l4
DECLARE Party IS ONE OF Seller
DECLARE Action IS ONE OF ship, `arrange pickup`

GIVETH A DEONTIC Party Action
`either way of delivering` MEANS
     (PARTY Seller MUST ship WITHIN 14 HENCE FULFILLED LEST BREACH)
  ROR
     (PARTY Seller MUST `arrange pickup` WITHIN 7 HENCE FULFILLED LEST BREACH)
```

`RAND` binds more tightly than `ROR`: `A ROR B RAND C` means `A ROR (B RAND C)`.
A combination can follow `HENCE` or `LEST`, so one event can start several duties.

### What an open combination lists

When a `#TRACE` ends before a `RAND` or `ROR` is decided, the result lists the duties still waiting, joined by `AND` for a `RAND` and by `OR` for an `ROR`:

```l4
DECLARE Party IS ONE OF Alice, Bob
DECLARE Action IS ONE OF act

GIVETH A DEONTIC Party Action
`a` MEANS PARTY Alice MUST act WITHIN 10

GIVETH A DEONTIC Party Action
`b` MEANS PARTY Bob MUST act WITHIN 10

#TRACE (`a` RAND `b`) AT 0 WITH
  WAITUNTIL 1
```

```text
(PARTY Alice MUST act WITHIN 9 HENCE FULFILLED) AND PARTY Bob MUST act WITHIN 9 HENCE FULFILLED
```

A rule that you name twice in a combination is usually listed once, and the order can differ from the order you wrote.
A duty that you write out in full twice is listed twice.

### Rules that take an input

A rule can take an input and pass it on, as a monthly duty passes the next month to the rules that follow.
When two rules start each other again under a `RAND` or an `ROR`, write the input the same way in both, such as `n + 1` here:

```l4
DECLARE Party IS ONE OF Alice, Bob
DECLARE Action IS ONE OF act

GIVEN n IS A NUMBER
GIVETH A DEONTIC Party Action
`x` n MEANS PARTY Alice MUST act WITHIN 1 LEST (`x` (n + 1) RAND `y` (n + 1))

GIVEN n IS A NUMBER
GIVETH A DEONTIC Party Action
`y` n MEANS PARTY Bob MUST act WITHIN 1 LEST (`x` (n + 1) RAND `y` (n + 1))

#TRACE `x` 1 AT 0 WITH
  WAITUNTIL 12
```

This lists Alice's duty once and Bob's once.
If the two rules write the input differently, L4 may not see that the duties are the same.
It then lists each one again and again, twice as often with every deadline that passes, and the run becomes slow.

If the next input takes more than a short sum to work out, declare one function for it at the top of the file and use it in both rules.
The same can happen when one rule continues with a `RAND` and the other with an `ROR`. There is no way around that yet, so keep such a `#TRACE` short.

## Related pages

- [Regulative rules](README.md): the parts of a rule and `#TRACE`
- [DEONTIC](DEONTIC.md): the type of rules, and how they are evaluated
- [How obligations unfold](../../concepts/legal-modeling/regulative-rules.md): the model behind deadlines and events
