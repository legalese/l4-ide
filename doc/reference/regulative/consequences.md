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
- A rule whose `WITHIN` computes below zero was past its deadline when it became active. It fails at that moment, not before it existed, and the rule that follows counts from there.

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
- a name that already means something in scope refers to it, and matches only an event that carries that value. That covers an input of the rule, a local value, a value defined elsewhere in the file, and one that is imported. With `GIVEN price IS A NUMBER`, `MUST pay price` is fulfilled only by a payment of `price`;
- a name that nothing else uses is a placeholder. It matches any value in that position, and names it for `PROVIDED` and for the rules after `HENCE`.

A name that is a constructor, such as `deliver` or `payment` above, is that constructor, as it is everywhere else.
A name that is only a field, such as `amount` in `` `pay invoice` amount ``, is a placeholder, so that naming the field says "any amount".
A field whose name is also a value in scope, a constant of the file or an input of the rule, refers to that value like any other name, and a value of another type than the slot's is a type mismatch.
A field whose name is also a function in scope is refused.
The function can be one the file defines or an imported one, such as the prelude's `sum`, `count` or `max`.
The field is a placeholder where it is written, so the name's only other meaning is the function, and an action cannot be compared with a function: `l4 check` says so (`check/action-pattern-not-comparable`).
With `IMPORT prelude`, a field called `sum` is such a case:

```l4
IMPORT prelude

DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF `pay invoice` HAS sum IS A NUMBER

GIVETH A DEONTIC Party Action
`pay a sum` MEANS
  PARTY Buyer
  MUST `pay invoice` sum
  WITHIN 30
```

```text
This pins a value that cannot be compared.

  sum (defined at prelude.l4:267:1-4)

is of type

  FUNCTION FROM LIST OF NUMBER TO NUMBER

An action written with a value in it accepts only events carrying that
same value, which means comparing the two. Two functions cannot be
compared, so no event could ever match this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

When several functions have the name, as the prelude's two `max` do, the error lists each one with its type: see [A function named in an action](../errors/README.md#a-function-named-in-an-action).
Give the placeholder another name, one that nothing else in scope uses: ``MUST `pay invoice` `invoice sum` ``.
A use of `sum` in the rule's `PROVIDED` may draw errors of its own, because the name still means the function as well as the placeholder.
Write the new spelling wherever the rule means the placeholder, and those errors go with the refusal.

A rule cannot be compared, so naming one as an argument is an error; to compare with what a rule gives, apply it in brackets, as in `MUST pay (double 5)`.
If an input of the rule has the same name as a definition at the top of the file, the name is ambiguous in the action as it is in the rest of the rule, and `l4 check` says so (`check/ambiguous-identifier`): rename one of the two.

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

To compare with something computed, put the expression in brackets: `MUST payment (price PLUS 50)`.
Without the brackets, `PLUS 50` would read as another argument of `payment`.
A call of a rule that you defined with words of its own can be written in the brackets as well: ``MUST payment (price `plus` 50)``.
A call that starts with a constructor or with a field of a record is not read as a call there, and is usually refused.

When a name written as an argument of the action refers to a value defined at the top of the file, or imported, `l4 check` adds a note that says which one, and where it is defined.
There is no note for a name that is the action itself, for an input or other local value, or for an expression in brackets, such as `(price PLUS 50)`.
A name alone in brackets, ``(`standard deposit`)``, is the same as the name without them and draws the same note.
The note asks for nothing.
It is there so that a rule keeps meaning what it says if a file later defines a name that a placeholder was already using.
If a placeholder was meant, choose a name that is not already taken.

### EXACTLY (deprecated)

`EXACTLY` before a name or an expression says to compare an event's value with it.
`l4 check` warns that the keyword is deprecated (`lint/deprecated-exactly`) and says what to write instead: the name without the keyword, or the expression with its brackets.
The rule means the same with the keyword as without it, except in the three cases at the end of this section.

```l4
MUST payment (EXACTLY price)   -- deprecated
MUST payment price             -- means the same
```

The warning does not suggest dropping the keyword where that would change the rule.
That is the case when the name refers to nothing in scope, so that without the keyword it would be a placeholder, and the case when the name is both a value and a constructor, so that without the keyword it would be the constructor.
Fix the name there.
The third case is an expression in brackets that, without the keyword, would be read as a pattern that the rule does not mean.
It is an expression in which a name that is not read as a reference stands at the start of the brackets, in the arguments of the constructors that lead from the start, at any depth, or in an element of a `FOLLOWED BY`.
Such a name is a constructor with a word of a rule you wrote after it, a name that is both a value and a constructor, a field of a record, or a name that is not defined.
It is also an expression that starts with a name that refers to something and has an argument written with `FOLLOWED BY`, such as `(sumList (price FOLLOWED BY ns))`.
Without the keyword the brackets are usually read as a pattern in these cases, so the warning says to keep the keyword.
A constructor applied to plain arguments, `EXACTLY (Box 3)`, is advised as before.

When the action has several arguments, put an `EXACTLY` on one of them in parentheses.
`EXACTLY` takes everything to its right, so `MUST transfer EXACTLY 100 recipient` reads as one expression and does not type-check; write `MUST transfer (EXACTLY 100) recipient`.
An action with one argument needs no parentheses: `MUST pay EXACTLY 100`.

## RAND and ROR

`RAND` and `ROR` combine two rules that run at the same time, on the same events.

- `A RAND B` is fulfilled when both are fulfilled, and breached as soon as either is breached.
- `A ROR B` is fulfilled as soon as either is fulfilled, and breached only when both are breached.

When both sides are breached the result is one breach, dated at the event that revealed it.
If separate events revealed the two, `RAND` reports the earlier and `ROR` the later.
If one event revealed both, which is the usual case, they tie, and `RAND` reports its left side and `ROR` its right side, whichever deadline came first.
A `LEST BREACH` records no time, so a pair with one in it ties in the same way.
With three or more rules, one of them ending in a `LEST BREACH`, which breach is reported can depend on how you bracket them.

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

## Related pages

- [Regulative rules](README.md): the parts of a rule and `#TRACE`
- [DEONTIC](DEONTIC.md): the type of rules, and how they are evaluated
- [How obligations unfold](../../concepts/legal-modeling/regulative-rules.md): the model behind deadlines and events
