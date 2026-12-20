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

- A deadline counts from the moment its rule becomes active: from the start time for the first rule, and from the event that led to it for a rule after `HENCE` or `LEST`. Above, the buyer confirms at 10, so the seller must deliver by 15.
- Deadlines are relative. There is no absolute date such as "by 1 January 2026", and no `WITHIN 5 days OF event`: to count from an event, put the rule after the `HENCE` of the rule for that event, as above.
- As events are read, the time left shrinks: after an event at 12, what was `WITHIN 14` from 0 has 2 left.
- A rule without `WITHIN` has no deadline. It waits for its action however long it takes, and time alone never takes it to `LEST`.
- L4 finds that a deadline has passed when it reads an event, or a `WAITUNTIL` (see [EVENT](EVENT.md)), with a later time. The rule that follows starts at that event's time, and that event is not matched against it.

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

| Modal              | `HENCE` is taken when                                          | `LEST` is taken when           | `HENCE` default | `LEST` default |
| ------------------ | -------------------------------------------------------------- | ------------------------------ | --------------- | -------------- |
| `MUST`             | the action is taken in time                                    | the deadline passes without it | `FULFILLED`     | `BREACH`       |
| `MAY`              | the action is taken in time, or the deadline passes without it | never                          | `FULFILLED`     | not used       |
| `SHANT / MUST NOT` | the deadline passes without the action                         | the action is taken            | `FULFILLED`     | `BREACH`       |
| `DO`               | the action is taken in time                                    | the deadline passes without it | `FULFILLED`     | `BREACH`       |

For a prohibition the polarity flips: the deadline passing quietly is the good outcome. `HENCE` always names the outcome the rule wants, and `LEST` the one it does not.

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

## RAND and ROR

`RAND` and `ROR` combine two rules that run at the same time, on the same events.

- `A RAND B` is fulfilled when both are fulfilled, and breached as soon as either is breached.
- `A ROR B` is fulfilled as soon as either is fulfilled, and breached only when both are breached.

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

## Related pages

- [Regulative rules](README.md): the parts of a rule and `#TRACE`
- [DEONTIC](DEONTIC.md): the type of rules, and how they are evaluated
- [How obligations unfold](../../concepts/legal-modeling/regulative-rules.md): the model behind deadlines and events
