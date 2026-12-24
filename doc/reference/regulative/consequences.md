# Deadlines and consequences

A regulative rule says who must, may or must not act (see [PARTY, MUST, MAY, SHANT](PARTY.md)). This page covers the rest of the rule: the deadline (`WITHIN`), what follows (`HENCE`, `LEST`), how the action is matched (`PROVIDED`, and what a name in the action means), the end states (`FULFILLED`, `BREACH`), and rules that run side by side (`RAND`, `ROR`).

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

- A deadline counts from the moment its rule becomes active: from the start time for the first rule, from the event that completed the rule before it for a rule after `HENCE`, and from the moment the rule before it failed for a rule after `LEST`. Above, the buyer confirms at 10, so the seller must deliver by 15.
- A rule that failed by missing its deadline failed at that deadline, not at the later event that brought it to light. So with `MUST pay 1000 WITHIN 30 LEST (MUST pay 1100 WITHIN 14)`, the 14 days run from day 30 and close on day 44, whether the miss came to light on day 31 or day 5000. The same holds for a `MAY` whose deadline passed, and for the `HENCE` of a prohibition kept to the end of its window. A prohibition that was broken failed at the act that broke it, so its `LEST` counts from that act.
- Deadlines are relative. There is no absolute date such as "by 1 January 2026", and no `WITHIN 5 days OF event`: to count from an event, put the rule after the `HENCE` of the rule for that event, as above.
- As events are read, the time left shrinks: after an event at 12, what was `WITHIN 14` from 0 has 2 left.
- A rule without `WITHIN` has no deadline. It waits for its action however long it takes, and time alone never takes it to `LEST`.
- L4 finds that a deadline has passed when it reads an event, or a `WAITUNTIL` (see [EVENT](EVENT.md)), with a later time.
  An event exactly at the deadline is in time.
- The event that shows a deadline has passed is not used up by the rule that missed it. It is offered to the rule that follows, so a late payment that is the first thing recorded can still discharge the `LEST` reparation it was written for, if it falls inside that reparation's own window.
- When one event is past several windows in a chain, a first chance, a second, a third, it is offered to each in turn until it reaches the first whose window is still open, and that is the rule it performs or fails.
  An event very many windows past a deadline can be slow to evaluate, and where the chain passes through a `RAND` or an `ROR` it can stop near a million windows with a [stack overflow error](../errors/README.md#infinite-loop-detected), so choose a unit of time that keeps the count in thousands.
- A rule that names itself after `LEST`, or a prohibition that names itself after `HENCE`, with a window that is never open, `WITHIN 0` or a negative `WITHIN`, never reaches an open window.
  L4 stops it with an error that begins "A chain of HENCE or LEST continuations has stalled" and gives the time of the event, not the name of the rule.
- A rule whose `WITHIN` computes below zero was past its deadline when it became active. It fails at that moment, not before it existed, and the rule that follows counts from there, unless an event stamped before it became active, and not after its deadline, comes first: then it fails at its deadline, and the rule that follows counts from there.
  When nothing follows and the rule ends in a breach, the breach says so: after the deadline it missed, it prints `but was only entered at, and so failed at` and the moment the rule became active.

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

## A name in an action

The action after the modal is a pattern, as in a [CONSIDER](../control-flow/CONSIDER.md): an event counts only if it fits it.
What a name in the action means depends on what the name already stands for:

- a value, such as `pay 1000` or `deliver "goods"`, matches only that value;
- a name that already means something matches only that value. It can be an input of the rule, a local value, or a value defined in the file or imported. With `GIVEN price IS A NUMBER`, `MUST pay price` is fulfilled only by a payment of `price`;
- a name that nothing else uses is a placeholder. It matches any value, and you can use it in `PROVIDED` and after `HENCE`.

A constructor, such as `deliver` or `payment` above, is that constructor, as it is everywhere else.

The name of a field, such as `amount` in `` `pay invoice` amount ``, works as a placeholder too, as long as nothing else has that name:

- If a value has the same name, the action refers to that value.
- If a function has the same name, `l4 check` reports [an error](../errors/README.md#a-function-named-in-an-action). With `IMPORT prelude`, that includes everyday words such as `sum`, `count`, `max` and `id`. Write ``MUST `pay invoice` `invoice sum` `` instead of ``MUST `pay invoice` sum``.

If an input of the rule has the same name as a definition in the file, `l4 check` cannot tell which one you mean: rename one of the two.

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

The payment of 99 does not fit, so it does not count; the payment of 100 does.

To compare with something computed, put it in brackets:

| To compare with     | Write                                                           |
| ------------------- | --------------------------------------------------------------- |
| a calculation       | `MUST payment (price PLUS 50)`                                  |
| what a rule gives   | `MUST payment (double 5)` or ``MUST payment (price `plus` 50)`` |
| a field of a record | `MUST payment (order's total)`                                  |

If the brackets start with a constructor and call a rule, as in ``(Red `mixed with blue`)``, give the value a name in a `WHERE` and write that name in the action.

When a name refers to a value defined in the file or imported, `l4 check` adds [a note](../errors/README.md#a-name-in-an-action-refers-to-something-in-scope) that says which one.
If you meant a placeholder, choose another name.

### EXACTLY (deprecated)

`EXACTLY` before a name or an expression says to compare an event's value with it.
An action does that without the keyword, so `l4 check` warns (`lint/deprecated-exactly`) and says what to write instead.

```l4
MUST payment (EXACTLY price)   -- deprecated
MUST payment price             -- means the same
```

In a few cases the keyword cannot simply be dropped, and the warning says so.
[EXACTLY is deprecated](../errors/README.md#exactly-is-deprecated) lists what to write in each.

`EXACTLY` takes everything to its right, so put it in brackets when another argument follows: `MUST transfer (EXACTLY 100) recipient`.

## RAND and ROR

`RAND` and `ROR` combine two rules that run at the same time, on the same events.

- `A RAND B` is fulfilled when both are fulfilled, and breached as soon as either is breached.
- `A ROR B` is fulfilled as soon as either is fulfilled, and breached only when both are breached.

When both sides are breached the result is one breach, the breach of one side.
A `RAND` reports the side whose failure took effect first, because the first failure already loses it.
An `ROR` reports the side whose failure took effect last, because that is when its last alternative missed its chance.
When the two took effect at the same moment, a `RAND` reports the left side and an `ROR` the right side.
What counts is when each failure took effect, not which event revealed it, and not how a chain of `RAND`s or of `ROR`s is bracketed; written the other way round, the same rules give the same breach, except on a tie, which a `RAND` gives to the side written first and an `ROR` to the side written last.
See [When a breach happened](#when-a-breach-happened) for the moment a failure takes effect.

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

When a `#TRACE` ends before a `RAND` or `ROR` is decided, the result lists the duties still waiting, joined by `AND` for a `RAND` and by `OR` for an `ROR`.
If a combination joined only by `RAND`s, or only by `ROR`s, names the same rule twice, the result lists its duty once (for rules that take an input, see [Rules that take an input](#rules-that-take-an-input)).
Which of its places is the one listed depends on the operator: a `RAND` lists it where you first wrote it, so its duties come in the order you wrote them, and an `ROR` lists it where you last wrote it, so a duty you name again further on moves toward the end.
The duties in the list are the same either way; only their order differs from the order of the rule.
Here Alice, Bob and Carol each owe one duty, and `a` is named twice:

```l4
DECLARE Party IS ONE OF Alice, Bob, Carol
DECLARE Action IS ONE OF act

GIVETH A DEONTIC Party Action
`a` MEANS PARTY Alice MUST act WITHIN 10 LEST BREACH

GIVETH A DEONTIC Party Action
`b` MEANS PARTY Bob MUST act WITHIN 10 LEST BREACH

GIVETH A DEONTIC Party Action
`c` MEANS PARTY Carol MUST act WITHIN 10 LEST BREACH

#TRACE ((`a` ROR `b`) ROR (`c` ROR `a`)) AT 0 WITH
  WAITUNTIL 1
```

`l4 run` lists Bob, then Carol, then Alice:

```text
(PARTY Bob MUST act WITHIN 9 HENCE FULFILLED LEST BREACH) OR (PARTY Carol MUST act WITHIN 9 HENCE FULFILLED LEST BREACH) OR PARTY Alice MUST act WITHIN 9 HENCE FULFILLED LEST BREACH
```

With `RAND` in place of every `ROR`, the same rule lists Alice, then Bob, then Carol.

A combination that mixes `RAND` and `ROR` can list a duty more than once, because each operator lists a duty once for itself: with the same `a`, `b` and `c`, ``((`a` RAND `b`) ROR (`a` ROR `c`))`` lists Alice twice.
Rules that name each other can mix them too, and then a duty can be listed many times, the number doubling with each window the `#TRACE` waits: see [Rules that take an input](#rules-that-take-an-input).

L4 treats two duties as one only when they are the same rule.
A duty that is written out in full twice is two duties, and so is a rule that a `LEST` or a `HENCE` starts directly and a `RAND` or an `ROR` starts again, and each is listed.
In the first `#TRACE` below, `x` hands over to `y` directly with its `LEST`, and `y` names itself again inside a `RAND`, so Bob's duty is listed twice.
In the second, Alice's duty is written out twice, so it is listed twice:

```l4
DECLARE Party IS ONE OF Alice, Bob
DECLARE Action IS ONE OF act

GIVETH A DEONTIC Party Action
`x` MEANS PARTY Alice MUST act WITHIN 1 LEST `y`

GIVETH A DEONTIC Party Action
`y` MEANS PARTY Bob MUST act WITHIN 1 LEST (`x` RAND `y`)

#TRACE `x` AT 0 WITH
  WAITUNTIL 4

#TRACE (PARTY Alice MUST act WITHIN 10 LEST BREACH) RAND (PARTY Alice MUST act WITHIN 10 LEST BREACH) AT 0 WITH
  WAITUNTIL 1
```

`l4 run` lists Bob, then Alice, then Bob again for the first, and Alice twice for the second:

```text
(PARTY Bob MUST act WITHIN 0 HENCE FULFILLED LEST (x RAND y)) AND (PARTY Alice MUST act WITHIN 0 HENCE FULFILLED LEST y) AND PARTY Bob MUST act WITHIN 0 HENCE FULFILLED LEST (x RAND y)
(PARTY Alice MUST act WITHIN 9 HENCE FULFILLED LEST BREACH) AND PARTY Alice MUST act WITHIN 9 HENCE FULFILLED LEST BREACH
```

### Rules that take an input

A rule can take an input and pass it on, as a monthly duty passes the next month to the rules that follow.
Write the input the same way in every rule that passes it on.
If working the input out takes more than a short calculation, for example a `GIVEN … YIELD`, declare a function for it once, at the top of the file, and use that function in every rule that passes the input on, with its inputs in the same order.
These help, but they do not stop every case, and the cases measured to still list a duty many times are listed at the end of this section.
Here `x` and `y` each pass the next number to both rules, and both write it as `n + 1`:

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

`l4 run` lists Alice's duty once and Bob's once:

```text
(PARTY Alice MUST act WITHIN 0 HENCE FULFILLED LEST ((x OF (n PLUS 1)) RAND (y OF (n PLUS 1)))) AND PARTY Bob MUST act WITHIN 0 HENCE FULFILLED LEST ((x OF (n PLUS 1)) RAND (y OF (n PLUS 1)))
```

If the rules write the same value in different ways, L4 may not see that the duties are the same, and a duty can be listed many times.
Here `x` passes `bump n`, a use of a function that adds 1, and `y` passes `n + 1`:

```l4
DECLARE Party IS ONE OF Alice, Bob
DECLARE Action IS ONE OF act

GIVEN k IS A NUMBER
GIVETH A NUMBER
bump k MEANS k + 1

GIVEN n IS A NUMBER
GIVETH A DEONTIC Party Action
`x` n MEANS PARTY Alice MUST act WITHIN 1 LEST (`x` (bump n) RAND `y` (bump n))

GIVEN n IS A NUMBER
GIVETH A DEONTIC Party Action
`y` n MEANS PARTY Bob MUST act WITHIN 1 LEST (`x` (n + 1) RAND `y` (n + 1))

#TRACE `x` 1 AT 0 WITH
  WAITUNTIL 3

#TRACE `x` 1 AT 0 WITH
  WAITUNTIL 6
```

Alice's duty and Bob's are each listed twice with `WAITUNTIL 3` and 16 times with `WAITUNTIL 6`.
With `WAITUNTIL 12` each is listed 1,024 times, a result too long to print here.
The number doubles with each window the `#TRACE` waits, so a longer wait makes the run slow.
Checking the input first in one of the rules does not prevent this: if `x` first checks `n`, as an end-of-term check does, `WAITUNTIL 12` still lists Alice's duty once and Bob's 11 times.
Two functions that work out the same next period in different ways, one used in each rule, have the same effect, even when both rules check part of it, such as its year: declare one function and use it in both.

Writing the input the same way does not always prevent it either.
With the `WITHIN 1` of the examples above, each of these was measured to list Alice's duty and Bob's 1,024 times with `WAITUNTIL 12`:

- `x` continues with a `RAND` of the two rules and `y` with an `ROR` of the same two, with or without an input, as in the first example with `ROR` in `y`.
- Both rules pass an input worked out by a function that each writes out in place with `GIVEN … YIELD`, such as `map (GIVEN k YIELD k + 1) n`, written the same way in both.
- Both rules pass a long sum written out in full, `n` with thirty `+ 0` and then `+ 1`.
- Both rules use the same function, with its inputs in a different order, `` `add` n 1 `` in `x` and `` `add` 1 n `` in `y`.

For the last three, a function declared once at the top of the file and used in both rules, with its inputs in the same order, listed each duty once.
For the first, no way of writing it that lists each duty once is known yet.

## When a breach happened

A breach has two instants.

- **When it took effect.** For a missed deadline, the deadline, or, for a rule that was already past its deadline when it became active, the moment it became active, unless an event stamped before it became active, and not after its deadline, comes first, and then the deadline (see [WITHIN](#within)). For a broken prohibition, the act that broke it. For a `BREACH` written in a `HENCE` or `LEST`, the moment that rule counts from: the missed deadline under a `LEST`, the act that broke a prohibition under its `LEST`, and the act (or a kept prohibition's deadline) under a `HENCE`. For a `BREACH` written directly in the rule that is traced, the start of the run.
- **When it came to light.** The time of the event that showed it. L4 learns that a deadline has passed from an event stamped after it, so a deadline of 5 that nothing shows until an event at 10 took effect at 5 and came to light at 10. An event stamped before the rule became active can show a miss that takes effect only when the rule becomes active, and then the breach came to light before it took effect.

A combination is breached at the moment its parts' failures took effect, worked out the way the operators read: a `RAND` at the earliest, an `ROR` at the latest, and inside out when they are nested.
With `(P MUST x WITHIN 1 ROR Q MUST y WITHIN 10) RAND R MUST z WITHIN 5` and nobody acting, the `ROR` holds until Q's deadline at 10, so the `RAND` is lost at 5, by R: not at 1, because P's miss lost nothing while Q could still act.
The breach is the one of the part that fixed that moment, here R's.

A missed deadline's report says when it came to light, as the `at` under the event that showed it.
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

Both took effect at 5, so the left part's breach is the result.
Written the other way round, it reports the same moment and Q's failure.
`NEVERMATCHESPARTY` and `NEVERMATCHESACT` are how a `WAITUNTIL` event prints.

A `BREACH` that a rule declares is reported as it is written, and takes the moment that its `HENCE` or `LEST` counts from.
Here Alice's deadline is 8 and Bob's is 2, with a `BREACH` after it:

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

Bob's `BREACH` took effect at 2, when his deadline passed, so it is the result, and Alice's deadline at 8 does not matter:

```text
DEONTIC BREACHED:
  BREACH
  BY Bob
  BECAUSE "late"
```

Both examples are in [one file](breach-dating-example.l4).

No command writes when a breach took effect as data today.
`l4 lts --json` writes when a missed deadline came to light, as `seenAt`, beside its deadline as `due`.
`l4 run --json` writes the report above as text, `l4 batch` leaves out a `#TRACE`, and the decision service (`jl4-service`) does not run a contract rule.

## Related pages

- [Regulative rules](README.md): the parts of a rule and `#TRACE`
- [DEONTIC](DEONTIC.md): the type of rules, and how they are evaluated
- [How obligations unfold](../../concepts/legal-modeling/regulative-rules.md): the model behind deadlines and events
