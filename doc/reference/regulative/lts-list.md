# Tracking regulative state

A contract moves on as things happen: goods are delivered, a payment is made, a deadline passes.
`l4 lts` shows where it stands now: who owes what, by when, and what can happen next.

You give it a file with a `#TRACE`, which is a contract plus the events so far (see [Testing with #TRACE](README.md#testing-with-trace)).

## Example

A seller must deliver within 3 days.
The buyer then has 7 days to pay 100, or another 14 days to pay a late price of 120.
So far, the seller has delivered on day 2.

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
    LEST
      PARTY Buyer
      MUST payment 120
      WITHIN 14
  LEST BREACH BY Seller BECAUSE "late delivery"

#TRACE `sale contract` AT 0 WITH
  PARTY Seller DOES delivery AT 2
```

**Example file:** [lts-list-example.l4](lts-list-example.l4)

```bash
l4 lts lts-list-example.l4
```

```text
`sale contract` — after 1 event, the clock stands at 2 (the #TRACE on line 23)
    PARTY Seller DOES delivery AT 2
  Standing: in progress.

  Owed now:
    - Buyer MUST payment OF 100 — due by 9 (7 from now)

  What would discharge it (the contract ends fulfilled):
    - Buyer does payment OF 100 now (at 2) → fulfilled

  What would move things along (neither ends nor breaches it):
    - nothing happens by 9 (the clock reaches 10) → then:
          · Buyer MUST payment 120 — due by 23 (13 from now)

  Next deadline: 9 (Buyer: payment OF 100)
```

The buyer owes 100 by day 9, and paying it completes the contract.
If day 9 passes without payment, the buyer is not in breach yet: they then owe 120 by day 23.

## Sections of the list

| Section                               | What it tells you                                                           |
| ------------------------------------- | --------------------------------------------------------------------------- |
| **Standing**                          | whether the contract is in progress, fulfilled or breached, and by whom     |
| **Owed now**                          | who must, may or must not do what, and until when                           |
| **What would discharge it**           | what completes the contract if done now                                     |
| **What would put someone in breach**  | which action or missed deadline breaks the contract, and who is to blame    |
| **What would move things along**      | which action or missed deadline leads to a next step, and what is owed then |
| **What the contract would pass over** | which action would change nothing, and why                                  |
| **What could not be tried**           | what the list could not work out, and why                                   |
| **Next deadline**                     | the soonest deadline, and whose it is                                       |
| **Looking further ahead**             | how the contract can still end, more than one step from now                 |

- A section with nothing to show is left out.
- Times are the numbers used in the `#TRACE`. "Now" is the time of the last event.
- For a deadline of 9, acting at 9 is in time and acting at 9.5 is late. The list tries a missed deadline one full step later, so it says `the clock reaches 10`.
- Each "What …" section looks one step ahead. The list tries each owed action, done now, and each deadline passing, and reports what the contract says. It does not try other events.
- A rule can take the party or the action as an input. The list then shows the action with its values, such as `alice does repay OF 1000`, while **Owed now** keeps the rule's name for the party, such as `borrower`.

## Looking further ahead

The last section follows a contract in progress from step to step:

| It says                                                                | Meaning                                                                             |
| ---------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| `it can end fulfilled: …`                                              | these steps complete it                                                             |
| `whatever anyone does or leaves undone, it ends in breach`             | nobody can save it: the duties contradict each other, or every path breaches        |
| `once …, it can only end in breach`                                    | the step after which it is lost, though before it was not                           |
| `no way to end fulfilled was found in 40 situations, each act tried …` | none was found, but there can be one: at another time, with another value, or later |

- An action is tried as early as it can be done: now, and after each deadline.
- It stops after 40 situations. `--ahead N` sets another number, and `--ahead 0` leaves the section out.
- A file that uses `FETCH` or `POST` is not followed, so that nothing is sent more often than you expect.

## Open choices

A rule can leave part of the action to the party.
Here the buyer may pay any price of 20 or more: `MUST payment price PROVIDED price >= 20`.

**Example file:** [lts-list-price-example.l4](lts-list-price-example.l4)

```text
  What would discharge it (the contract ends fulfilled):
    - Buyer does payment OF price, with any `price` for which price AT LEAST 20 holds now (at 0) → fulfilled
      this obligation's pattern matches any `price` the condition accepts: the rule binds it and tests it only through that condition
      the verdict above is one act's, not the set's: `price` = 20 was replayed, and another member may end elsewhere
```

The list tries one value and names it in the last line.
"Fulfilled" is the answer for a price of 20 only: in this contract, paying more leaves the seller owing a refund.
To check another price, add that payment to the `#TRACE`.

A rule can also leave the whole action open, and the list then says that the party `does anything` ([lts-list-anything-example.l4](lts-list-anything-example.l4)).
If you did not expect that, check the spelling of the action: [a name that nothing else uses](consequences.md#a-name-in-an-action) matches any action.

## Alternatives

With `ROR`, one of several duties is enough.
A duty that was missed stays on the list as `no longer available`, and the contract goes on with the others.
Here the tenant had to pay rent by day 7, or the landlord has to repair by day 10:

**Example file:** [lts-list-either-example.l4](lts-list-either-example.l4)

```text
  Owed now:
    - no longer available (this alternative was lost; the contract stands): Tenant is in breach: MUST `pay rent` was due by 7; the clock reached 8 without it
    - Landlord MUST repair — due by 10 (2 from now)
```

- When every alternative is missed, the contract is breached, and **Standing** names one of the breaches.
- With three or more alternatives, missed ones that are bracketed together share one entry, which names only one of them. Without brackets, the last two count as bracketed together.
- With `RAND`, every duty counts, so one missed duty breaches the contract.

See [RAND and ROR](consequences.md#rand-and-ror).

## Options

| Option            | What it does                                                                                                                            |
| ----------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `--contract NAME` | shows a rule before anything has happened, without a `#TRACE`. The rule must take no inputs. Leave out the backticks: `"sale contract"` |
| `--all`           | also shows every contract that no `#TRACE` runs, before anything has happened. One that takes inputs is shown with sample values        |
| `--ahead N`       | how many situations to look at for **Looking further ahead**: 40 if you leave it out, 0 for none                                        |
| `--steps`         | adds what each event did                                                                                                                |
| `--json`          | gives the same answers as JSON                                                                                                          |
| `--fixed-now`     | sets the time that `NOW` and `TODAY` use, such as `2025-01-31T15:45:30Z`                                                                |

### Past steps

`--steps` adds one line for each time a duty looked at an event:

```text
  Steps, in order:
    at 2: Seller does delivery at 2; Seller MUST — done; on to what follows
    at 2: Buyer MUST — no more events; still waiting
```

A line can also say that an event was passed over, or that a deadline was missed.
A line about a missed deadline starts with the time before the event that revealed it.

### JSON output

`--json` gives one object for each `#TRACE`:

| Key                                                              | What it holds                                                                              |
| ---------------------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| `contract`, `line`, `events`                                     | the contract, where its `#TRACE` is, and the events so far                                 |
| `clock`                                                          | the time of the last event, or `null` if it is not known                                   |
| `standing`                                                       | a `status` (`inProgress`, `fulfilled`, `breached` or `notEvaluated`), and any breach       |
| `owed`                                                           | the duties, each with its `party`, `modal`, `action` and deadline                          |
| `discharging`, `breaching`, `advancing`, `passedOver`, `untried` | the five "What …" sections, in the order of the table above                                |
| `nextDeadline`, `deadlineNotKnown`                               | the soonest deadline, and the duties whose deadline is not known                           |
| `ahead`                                                          | **Looking further ahead**, for a contract in progress (below)                              |
| `steps`                                                          | the past steps, only with `--steps`                                                        |
| `format`                                                         | the version of this format, which changes only when a key or a fixed value changes meaning |

If you write a program that reads it:

- Use `dueBy` for the deadline. It is a number, while `dueWithin` is the text of the `WITHIN` in the rule. `dueBy` is missing if there is no deadline, or if it is not known yet.
- In `steps`, `party` is `null` until the party is worked out. Until then, `partyAsWritten` has the words of the rule.
- An entry in `owed` with the kind `lapsed` is a missed alternative. It has a `breach` instead of a `party`, `action` and deadline. Several can share one entry, so do not count them.
- `ahead` has `fulfilledBy` (the steps to fulfilment, or `null`), `alwaysBreached` with `breachedBy`, `breachedOnce` (one list of steps for each way to lose it), and how many `situations` were looked at. `allSituations` is `true` when there were no more.
- The same action can appear as `payment 100` and as `payment OF 100`.
- A breach lists its failures under `names`, and `anchor` says which of them the other keys describe, counting from 0.
- A broken prohibition has a `missed` that starts with `MUST NOT`. If the rule has its own `LEST BREACH`, there is no `missed`, only the `party` named after `BY` and the `reason` given after `BECAUSE`.

## Limits

- **Outside calls:** the contract is run again for every action and deadline the list tries. A rule that uses `FETCH`, `POST` or an LLM makes its call each time, which matters if the call costs money or changes something.
- **Endless rules:** there is no time limit, so a rule that never finishes keeps the command running.
- **Named deadlines:** a deadline written as a name, such as `` WITHIN `the grace period` ``, is not known until the first event. Until then, **Next deadline** says so ([lts-list-grace-example.l4](lts-list-grace-example.l4)).
- **Computed dates:** if the time of the last event cannot be worked out, the heading says that the clock is not known, and no dates are shown.

## Related pages

- [Regulative rules](README.md): the parts of a rule and `#TRACE`
- [Deadlines and consequences](consequences.md): `WITHIN`, `HENCE`, `LEST`, `RAND`, `ROR`
- [EVENT](EVENT.md): events and `WAITUNTIL`
- [l4 lts](../../tutorials/getting-started/l4-cli/lts.md): the command at a glance, with common tasks
