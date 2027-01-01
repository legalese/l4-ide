# EVENT

An event records that a party did an action at a time. A list of events is what a regulative rule is evaluated against: it decides which duties are fulfilled or breached.

## Syntax

```text
PARTY party DOES action AT time        -- in a #TRACE
EVENT party action time                -- as a value, for EVALTRACE
GIVEN e IS AN EVENT party action       -- as a type, for an input
```

| Part     | Type            | Meaning                      |
| -------- | --------------- | ---------------------------- |
| `party`  | the party type  | who acted                    |
| `action` | the action type | what they did                |
| `time`   | `NUMBER`        | when, on the rule's timeline |

In a `#TRACE` that starts at a date, each time written in its events is a `DATE` instead; see [Traces on the calendar](dated-traces.md).

## Example

```l4
DECLARE Person IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  delivery
  payment HAS amount IS A NUMBER

GIVETH A DEONTIC Person Action
`sale contract` MEANS
  PARTY Seller
  MUST delivery
  WITHIN 3
  HENCE
    PARTY Buyer
    MUST payment 100
    WITHIN 7

-- Events in a #TRACE
#TRACE `sale contract` AT 0 WITH
  PARTY Seller DOES delivery AT 2
  PARTY Buyer DOES payment 100 AT 5

-- The same events as values, for EVALTRACE
#EVAL EVALTRACE `sale contract` 0 (LIST (EVENT Seller delivery 2), (EVENT Buyer (payment 100) 5))
```

`EVALTRACE` takes the rule, the start time and the list of events, and returns the rule's state after them; see [DEONTIC: Evaluation](DEONTIC.md#evaluation).

## How events are read

- Events are read in order, and each moves the clock to its time. A `#TRACE` that starts at a number first puts the events written with `AT`, or as `EVENT p a t`, in time order, whether a time is a number or a name for one, and events at one time stay in the order you wrote them; a `WAITUNTIL` stays where you wrote it, and so does an event whose time cannot be worked out before the trace runs, and an event given as any other expression ([Dated traces](dated-traces.md)). `EVALTRACE` reads the list it is given as it stands ([The order events are taken in](#the-order-events-are-taken-in)).
- An event by the rule's party whose action matches the rule fulfils it (or, for a prohibition, breaches it).
- An event by another party, or with another action, is skipped; only its time counts.
- An event after a deadline shows that the deadline has passed, and the rule moves on to `LEST` (or, for a `SHANT`, to `HENCE`, because the prohibition was kept), which is offered that same event; see [Deadlines and consequences](consequences.md#within).

## The order events are taken in

A `#TRACE` that starts at a number puts its events in time order before it looks at any, so an event written after a later one is still taken first.
An `EVALTRACE` that is given its own list does not: it takes the events in the order they are given, so a list that is out of time order runs out of time order, and in two calls the second goes on from where the first ended.
An event written `EVENT p a t` is put in order by its time `t` as one written `PARTY p DOES a AT t` is.
A `WAITUNTIL` stays where it is written in a `#TRACE`, so one written before an earlier event takes the clock forward first.
In [trace-order-example.l4](trace-order-example.l4) the rent is due within 10, and a ping at 12 and a payment at 5 are given four ways.
As a `#TRACE` the payment comes first, and the rent is fulfilled.
As one `EVALTRACE` list the ping comes first, after the deadline, and the contract is breached by it.
In two calls, `[ping 12]` and then `[pay 5]`, the first call ends in the same breach, and the payment at 5 after it does not undo it.
A `#TRACE` that writes `WAITUNTIL 12` and then the payment at 5 is breached too: the `WAITUNTIL` stays where it is written, so the clock reaches 12 before the payment is looked at.

## WAITUNTIL

`WAITUNTIL time` is an event that matches no party and no action. Use it to let time pass without anyone acting, so that a deadline runs out:

```l4
DECLARE Person IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF delivery

GIVETH A DEONTIC Person Action
`delivery duty` MEANS
  PARTY Seller
  MUST delivery
  WITHIN 3

#TRACE `delivery duty` AT 0 WITH
  WAITUNTIL 10
```

This gives a breach: the deadline at 3 passed with no delivery.

This works whatever type the parties have: a name from an enumeration, as here, or a `STRING`, a `NUMBER`, a `LIST`, a date, a time or a record.
A `WAITUNTIL` that comes before a duty's deadline neither fulfils nor breaches that duty.
One written between two events, at a time between theirs, changes neither the answer nor the record: a deadline lapses when it passes, whichever event shows it.
The text of a breach names the event that showed the miss, so that much can change.

In a `#TRACE` that starts at a date, `WAITUNTIL` takes a date: `WAITUNTIL (YMD 2026 6 15)`; see [Traces on the calendar](dated-traces.md).

Older files write it ``(`WAIT UNTIL` 10)``, with a space and backquotes. That spelling still works and means the same thing, with a warning that it has been renamed `WAITUNTIL`; see [Built-in functions](../builtins/README.md).

In a `#TRACE`, the time needs no brackets, just as after `AT`: `WAITUNTIL start PLUS 5`.
Anywhere else, such as in a `LIST` of events for `EVALTRACE`, put brackets around a time that is more than one name or number: `WAITUNTIL (start PLUS 5)`.

## EVENT as a type

`EVENT` names the type of events as well as the function that makes one.
Written as a type it takes the type of the parties and the type of the actions, so a rule can take an event as an input and read it with `CONSIDER`, and another rule can build an event and hand it on.
The time of an event built as a value is always a `NUMBER`.
Only the events written in a `#TRACE` that starts at a date take a `DATE` instead ([Traces on the calendar](dated-traces.md)); an event built elsewhere is not checked against that trace's start.

```l4
DECLARE Person IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  delivery
  payment HAS amount IS A NUMBER

GIVEN e IS AN EVENT Person Action
GIVETH A NUMBER
`when it happened` e MEANS
  CONSIDER e
  WHEN EVENT party action time THEN time

GIVEN who IS A Person
GIVETH A NUMBER
`when it was delivered` who MEANS `when it happened` (EVENT who delivery 2)

#EVAL `when it was delivered` Seller
```

This gives `2`.

A `WAITUNTIL` is an event too, so a rule that reads events may be given one.
Its party and its action are not equal to any of your own parties or actions: `party EQUALS Seller` is `FALSE` for a `WAITUNTIL`, and `WHEN EVENT Seller action time` does not match it.
They are not values of your types, so a rule cannot use one as a value of its party or action type.
A rule that adds to the action, compares it with `>`, appends to the party, converts it with `TOSTRING`, reads a field of it or uses it as a condition is stopped when it is given a `WAITUNTIL`, with a message that says the event is a `WAITUNTIL`, which of its two parts the rule used, and as what: `The event is a WAITUNTIL: nobody acted in it, so it has no action to use as an operand of GREATER THAN`.
The time of a `WAITUNTIL` is an ordinary number and is read as any event's is.
A `CONSIDER` over an event that has a branch for every party of your party type, or for every action of your action type, and no `OTHERWISE`, has no branch for a `WAITUNTIL`, since neither its party nor its action is one of yours.
`l4 check` warns about it, asking for ``WHEN EVENT `_` `_` `_` THEN``; it warns too about a rule written as clauses that leaves the `WAITUNTIL` out.
It also warns about a `CONSIDER` of the party or the action itself that names every value and has no `OTHERWISE`, where that `CONSIDER` is all the branch does.
Where the cases still missing are too many to list in full, the warning, if there is one, does not ask for the `WAITUNTIL`.
Run anyway, such a rule stops, saying so: `The event WAITUNTIL 2 reached a CONSIDER that has no branch for it.` (a time that is worked out, such as `WAITUNTIL (1 PLUS 1)`, is not shown).
Add a branch that takes the party and the action as names, `WHEN EVENT party action time`, or an `OTHERWISE`.

A type of your own that is also called `EVENT` and takes two parameters is ambiguous with the built-in one wherever it is named; see [Several definitions with the same name](../errors/README.md#several-definitions-with-the-same-name).

## EVENT and @export

A rule published with `@export` cannot take an `EVENT` as an input or give one back as its result yet, because a request has no way to write one.
The same goes for a `LIST OF` events or a `MAYBE OF` an event.
`l4 check` warns at the `@export` line, and the service deploys the file's other rules without this one; see [An @export with an input or result that cannot be sent yet](../errors/README.md#an-export-with-an-input-or-result-that-cannot-be-sent-yet).
That error does not stop the rest of the file: it is still checked for type errors, and the editor still shows the results of its `#EVAL`s and `#EVALTRACE`s, this rule's included.
An `EVENT` that the rule builds or reads inside its body is not affected.

## Related pages

- [DEONTIC](DEONTIC.md): the type of rules that events are matched against
- [PARTY, MUST, MAY, SHANT](PARTY.md)
- [Regulative rules](README.md): `#TRACE`
