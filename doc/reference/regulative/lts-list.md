# What is owed now: `l4 lts`

You have a contract written in L4, and a record of what has happened so far: who did what, and when.
The question a party asks at that point is not "what does the contract say" but:

> **Given what has happened, what do I owe right now, what would discharge it, and what would put me in breach?**

`l4 lts` answers that question as a plain list.
It reads every `#TRACE` in a file (a trace is a contract plus the events that have happened to it, as taught in [Testing with #TRACE](README.md#testing-with-trace)) and for each one it prints:

1. **where the contract stands**: still in progress, fulfilled, or breached;
2. **what is owed now**: by whom, to do what, by when;
3. **what would discharge it**: which act, done now, ends the contract fulfilled;
4. **what would put someone in breach**: usually, the deadline passing;
5. **what would move things along** without ending anything;
6. **the next deadline**.

Every one of those answers comes from **running the contract**.
The list does not read the rule and guess what a `MUST` or a `SHANT` means.
For each thing that could happen it appends that event to the trace, runs the whole contract again, and reports what came out.
(The name, for the curious: the view it belongs to is the contract's "labelled transition system", its positions and the moves between them.
This list is one rendering of it: one position, and the moves one step ahead of it.)

## A worked example

**Example file:** [lts-list-example.l4](lts-list-example.l4)

A sale.
The seller must deliver within three days.
Once delivered, the buyer must pay 100 within seven days, and if the buyer misses that, a late price of 120 is owed within fourteen more.
The seller delivered on day 2.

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

Run it:

```bash
l4 lts lts-list-example.l4
```

What comes back, exactly:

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

Reading it from the top:

- **The heading** names the contract, counts the events, and says where the **contract clock** stands: the time of the last event as the file writes them, here day 2.
  The machine does not sort events, so after events at day 5 and then day 3 the clock stands at day 3, and a countdown is counted from there.
  A start or a stamp that the file writes as a name or a computed date, such as `AT Day (March 4 2025)`, is worked out by the evaluator, not read from the file; if it cannot be, the heading says the clock is not known here and no date is printed.
  Every "due by" below is on that clock.
  The events themselves are listed under it, in the form the command prints them, which is not always the form the file uses: `WAITUNTIL 31` is printed `WAITUNTIL OF 31`, and `pay 1000` is printed `pay OF 1000`.
- **Standing** is the short answer: _in progress_, _FULFILLED_, or _BREACHED_ with who and why.
  If the contract could not be run, it says _could not be worked out_ with the reason.
  An `ROR` whose alternatives are all breached, or an `RAND` that has such an `ROR` as one of its parts, shows _BREACHED_ with the one breach the evaluator reduces them to.
  Nothing is left that could meet the contract, so it is not in progress; see [Limits](#limits).
- **Owed now** is the list of obligations in force.
  There is one: the buyer must pay 100, due by day 9.
  That is 7 from now, because the seven days started when the seller delivered on day 2.
  A permission (`MAY`) is listed as _open until_ its date and a prohibition (`SHANT`) as _in force until_ it, because neither is due.
  The act is written as an event would write it: `payment OF 100` is the act `payment` with the amount 100.
- **What would discharge it** lists the acts that, done now, end the contract fulfilled.
  Paying 100 does.
- **What would move things along** lists what changes the position without ending it.
  Here, if nothing happens by day 9, the buyer is not yet in breach: the late-price clause takes over.
  Its `WITHIN 14` counts from the missed deadline, day 9, so it runs to day 23, as [Deadlines and consequences](consequences.md#within) says of any rule that follows a missed deadline.
  The list prints what would be owed after that ("then:").
- There is no **What would put someone in breach** section, because in this position nothing does: the late-price clause catches the missed deadline.
  In a position whose rule ends in `LEST BREACH`, the deadline passing does breach, and the section appears.
- **Next deadline** is the soonest date anything is due, and whose it is.
  It counts only the deadlines the list could confirm by running the contract past them.
  If an obligation has a deadline the list could not work out, the line says so and names it, rather than quietly leaving it out.

## The sections, and when each appears

A section is printed only when it has something in it.
The full set:

| Section                               | What it lists                                                                                                                                                                                                                                                                         |
| ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Owed now**                          | every obligation, permission and prohibition in force: who, `MUST`/`MAY`/`SHANT`, the act, and the date (due by, open until, or in force until). Also, marked as such, what is not in force but still part of the position: under `ROR`, an alternative that is `no longer available` |
| **What would discharge it**           | an act that, done now, ends the contract fulfilled. Where the rule leaves a value to the party (`MUST pay amount`), this is a SET of acts, "with any `amount`", and the two lines under it say so and name the one act that was run to check it                                       |
| **What would put someone in breach**  | an act, or a deadline passing, that ends the contract breached, with who is blamed and what they missed                                                                                                                                                                               |
| **What would move things along**      | an act, or a deadline passing, that leads to a new position, and what would be owed there                                                                                                                                                                                             |
| **What the contract would pass over** | an act the contract does not take, with the reason the obligation it was built for gives: it is not the awaited act, or its `PROVIDED` condition does not hold. Nothing changes                                                                                                       |
| **What could not be tried**           | a shape the list can name but cannot run, or an act that was not taken and whose reason it cannot give: see [Limits](#limits)                                                                                                                                                         |
| **Next deadline**                     | the soonest due date among everything owed, and whose it is; any obligation whose deadline could not be confirmed is named on the same line                                                                                                                                           |

The things the list tries are exactly the obligations' own acts (each one, done now by the party who owes it) and, for each distinct deadline, the clock running just past it with nothing happening.
"Just past" is one unit past: contract time counts in whole units, so the clock reaches 4 to pass a deadline at 3, even when another deadline falls at 4, because a deadline is passed only when the clock is later than it.
Only when two deadlines are less than a unit apart, which a contract whose numbers are whole does not have, does the clock go half-way to the next one, and a line can then read `the clock reaches 7.5`.
That is what "what could happen" means here; it is not every conceivable event.

## Acts the rule leaves open

A rule often does not name the act exactly.
`PARTY Buyer MUST return` leaves the whole act to the buyer.
`MUST payment price PROVIDED price >= 20` leaves the price but tests it.
In each case what discharges the obligation is not one act but a **set** of them, and that is what the list prints.
For the first, in a rule where the buyer must return after the seller delivers:

**Example file:** [lts-list-anything-example.l4](lts-list-anything-example.l4)

```text
  What would discharge it (the contract ends fulfilled):
    - Buyer does anything now (at 2) → fulfilled
      this obligation's pattern matches any act by Buyer: the rule binds `return` rather than naming an act
      the verdict above is one act's, not the set's: `return` = delivery was replayed, and another member may end elsewhere
```

Three things are being said, and it is worth keeping them apart:

1. **The set**: "anything", "with any `amount`", "with any `price` for which `price >= 20` holds".
   This comes from the rule's own text: a name in that position is filled in by the event, and a `PROVIDED` condition that mentions it is the only thing that narrows it.
2. **The verdict**: `→ fulfilled`.
   This is the contract's own answer, and it is an answer about **one** act: the list picked a value, ran the whole trace again with that act appended, and reports what came back.
3. **Which act that was**: the last line.
   The value is never invented.
   It is the other side of the condition when there is one (`price >= 20` gives 20, and `` price >= `the reserve` `` gives what the reserve comes to), else the simplest value of the type the rule declares for that place (`0` for a number, the first choice of a `DECLARE … IS ONE OF`), else, for an act the rule leaves open entirely, an act the file's own `#TRACE` already writes.

If the contract turns out not to take the act the list picked (a `PROVIDED price > 20` is not satisfied by 20), then nothing has been shown about the rest of the set, and the line moves to **What could not be tried** saying exactly that.
The same happens when no value could be built at all.

**The heading above the line is the verdict's, and the verdict is one act's.**
That is what the last line means by "not the set's".
The clearest case is a continuation that reads the value.

**Example file:** [lts-list-price-example.l4](lts-list-price-example.l4)

The buyer's rule is `MUST payment price PROVIDED price >= 20`, and what follows it is `HENCE (IF price = 20 THEN FULFILLED ELSE PARTY Seller MUST refund WITHIN 10)`.
Every price of 20 or more matches the rule, but only 20 discharges it, and a price of 21 leaves the seller owing a refund.
With no events yet, the list says:

```text
  What would discharge it (the contract ends fulfilled):
    - Buyer does payment OF price, with any `price` for which price AT LEAST 20 holds now (at 0) → fulfilled
      this obligation's pattern matches any `price` the condition accepts: the rule binds it and tests it only through that condition
      the verdict above is one act's, not the set's: `price` = 20 was replayed, and another member may end elsewhere
```

The list runs 20, so the line sits under **What would discharge it**, truthfully about 20 and about nothing else in the set.
The last line says _this obligation's_ pattern, because that is the only rule it was read from; the list's other sections are where the rest of the position is.

If you need the set's answer rather than one member's, write the members you care about as `#TRACE`s and read them.
The list offers acts, and a trace is how you ask about a particular one.

## Two rules side by side

Under `RAND` and `ROR` the list shows each alternative that is still open.
In this example the tenant must pay rent within 7 days or the landlord must repair within 10, and either is enough.

**Example file:** [lts-list-either-example.l4](lts-list-either-example.l4)

After the clock passes the tenant's deadline in `ROR`, the tenant's alternative is lost and the landlord's stands:

```text
`either duty` — after 1 event, the clock stands at 8 (the #TRACE on line 15)
    WAITUNTIL OF 8
  Standing: in progress.

  Owed now:
    - no longer available (this alternative was lost; the contract stands): Tenant is in breach: MUST `pay rent` was due by 7; the clock reached 8 without it
    - Landlord MUST repair — due by 10 (2 from now)
```

The lost alternative is listed under **Owed now**, marked `no longer available`, so that a reader sees that it was there and that the contract is not breached.
Under `RAND` the same miss breaches the whole contract at once, and the list says so under **Standing**.

### With three or more alternatives

Two lost alternatives share one entry only when they are bracketed together.
Without brackets, the last two rules count as bracketed together.
Say the rent and the repairs are both late, and the inspection can still be done:

| The rule                                      | Listed as `no longer available`          |
| --------------------------------------------- | ---------------------------------------- |
| `` `rent` ROR `repairs` ROR `inspection` ``   | the rent and the repairs, one entry each |
| `` (`rent` ROR `repairs`) ROR `inspection` `` | one entry for the two together           |

Either way the contract stands, and doing the inspection fulfils it.
To see what is still open, read the duties that are owed rather than counting the lost ones.

## `--steps`: what the contract did with each event

The list is the future.
`--steps` adds the past: one line for each time an obligation looked at an event, in the order the machine took them.

```text
  Steps, in order:
    at 2: Seller does delivery at 2; Seller MUST — done; on to what follows
    at 2: Buyer MUST — no more events; still waiting
```

Each line names the clock, the event, the party who owes the obligation, and what happened: the event was passed over (and why), the act was done and the contract moved on, or the deadline had passed.
A party that the rule writes as a constructor that takes nothing, such as `Buyer`, is named as it is.
Any other party is named as the rule wrote it, followed by `(as written; not yet resolved)`, until the machine has worked out whose it is.
That covers a name such as `borrower`, a constructor with arguments such as `Person OF "Alice"`, and a literal such as `"Alice"`.
After that the line names the party.
The number after `at` is the time on the contract clock.
Usually it is the time of the event the line is about.
A line about a missed deadline is the exception: it shows the time before that event, and says where the clock runs to.
Add `WAITUNTIL 10` to the trace in the worked example, and the buyer's deadline of day 9 is missed.
The steps then read:

```text
  Steps, in order:
    at 2: Seller does delivery at 2; Seller MUST — done; on to what follows
    at 2: the clock runs to 10 with nothing happening; Buyer MUST — deadline 9 passed without the act; on to the fallback
    at 10: the clock runs to 10 with nothing happening; Buyer MUST — not this party's event; passed over
    at 10: Buyer MUST — no more events; still waiting
```

The second line is the missed deadline.
It is dated 2, the time before the wait, and says the clock runs to 10.
The third line is the late-price clause that takes over, looking at the same wait, and it is dated 10.
An event that reveals a missed deadline is not used up by the obligation that missed it: the rule that follows is offered it, as [Deadlines and consequences](consequences.md#within) says, and here passes it over, because it is not the buyer's act.
The fourth line is the late-price clause waiting for what comes next.

If the contract names the same rule twice, with the same inputs or with none, the rule is run once.
Its steps then appear once, even where **Owed now** lists the duty twice.

## `--json`

`l4 lts --json FILE` prints the same answers as JSON, one object per trace, for a program to read.
Every kind of answer is a stable token in camelCase (`"kind": "owed"`, `"what": "partyMismatch"`), never a sentence, so that a program that switches on a token does not break when the wording of the text list is improved.
Numbers on the contract clock are JSON numbers.
`"format"` is the version of the shape; it changes only when a key or a token changes meaning.
The step log appears under `"steps"` only with `--steps`.
In a step, `"party"` is the party's name once the machine knows it, and a party that the rule writes as a constructor that takes nothing is known from the start.
Until then `"party"` is `null` and `"partyAsWritten"` holds the party as the rule wrote it.

Every breach, wherever it appears, says what it names under `"names"`, a list of the failures, and which of them the other keys of the breach describe under `"anchor"`, counting from 0.
A breach names one failure, so `"names"` has one entry and `"anchor"` is 0.
`"dueBy"` and `"dueWithin"` are the deadline for any modal, including a permission or a prohibition, which the text calls _open until_ and _in force until_.
They have different types.
`"dueBy"` is a number on the contract clock, and `"remaining"` is a number of units from now.
`"dueWithin"` is a string: the `WITHIN` as the rule writes it, such as `"7"` or ``"`the grace period`"``.
An entry has `"dueWithin"` while the machine has not worked the `WITHIN` out, and it can have `"dueBy"` beside it when the list confirmed the date.
A program that wants the date reads `"dueBy"` and does not parse `"dueWithin"`.
An act is spelled in two ways, and a program that matches entries across sections has to allow for both.
An act is spelled as the rule writes it, `"payment 100"`, only in the `"whose"` of a tick, which names the obligations whose deadline the tick runs out on, and in the `"then"` entries of `"advancing"`.
Here a tick is any entry whose `"kind"` is `"tick"` or `"noTick"`, whether it is an `"event"` or an entry of `"discharging"`.
Everywhere else an act is spelled as an event would write it, `"payment OF 100"`, and that includes the `"whose"` of `"nextDeadline"`.
An act with no arguments reads the same in both.
The party and the modal are spelled the same in both, so match on those and compare the act with that difference in mind.
Each entry of `"owed"` has a `"kind"`: `owed` for an obligation, permission or prohibition in force, and `lapsed` for an alternative of an `ROR` that is lost while the contract stands.
Two lost alternatives can share one `lapsed` entry, so do not count them; see [With three or more alternatives](#with-three-or-more-alternatives).
A violated prohibition is a breach whose `"missed"` is the prohibition (`MUST NOT sublet`) and whose `"due"` is the stamp of the act; no key names the modal, so a program tells it from a missed duty by that text.
`"clock"` is `null` when the clock is not known here.

## `--contract NAME`

`l4 lts FILE --contract NAME` lists a rule at its outset, as if the file held `#TRACE NAME AT 0 WITH` with no events, instead of the file's own `#TRACE` directives.
It is repeatable.
The rule is a `MEANS` that takes no inputs, at the top level or under a `§` heading, and its name is written without backticks: `--contract "sale contract"` finds `` `sale contract` MEANS … ``.

It refuses, and exits 1, when no rule has the name, when the rule is positively not a contract (a number, a text, a record), and when more than one rule has the name.
In that case it lists each rule with the line it is defined on, because two sections may each define a rule of the same name, and the command does not guess which is meant.

## Limits

- **The list is the evaluator's answer for the acts and the ticks it tries, and for no others.**
  It tries each obligation's own act and a clock tick past each deadline.
  A position can allow other events.
  An act or a tick the list reports as moving things along may be one the contract's own conditions would refuse in a longer run.
- **A deadline written as a name or an expression is not known before the machine works it out.**
  `WITHIN 7` is known at once.
  `` WITHIN `the grace period` `` is worked out by the machine at the first event the obligation looks at.
  Before that the obligation is listed under **What could not be tried** with the reason, and **Next deadline** names it as one whose deadline is not known here.
  The example below shows both positions.

  **Example file:** [lts-list-grace-example.l4](lts-list-grace-example.l4)

  Its deadline is the name `the grace period`.
  With no event yet, the list says:

  ```text
  What could not be tried:
    - time runs out on Tenant MUST `pay rent` — the WITHIN was never evaluated and is not a literal, so its deadline is not known here

  Next deadline: not known here — Tenant: `pay rent` has a deadline this list could not work out
  ```

  One event later, the machine has worked the deadline out, and the list says ``Next deadline: 7 (Tenant: `pay rent`)``.

- **An act the list cannot work out is not tried.**
  A rule can take its party, or what has to be done, as an input: `PARTY borrower MUST repay amount`.
  The list works both out as the contract does when an event arrives, and lists the act with their values: `alice does repay OF 1000`.
  **Owed now** keeps the rule's words for the party (`borrower MUST repay OF 1000`).
  It does not try the act when either is, or holds, a value with no written form (a function, an assumed term, a date with a time and a zone, or a value nested more than 200 levels deep), or when working it out fails, and lists it under **What could not be tried**, with the reason.
- **When one rule is used for several obligations, the list can sometimes not tell which of them passed an act over.**
  The list tries an act for each obligation in force, and says why the contract passed it over, for example that its `PROVIDED` condition does not hold.
  It gets that reason from the steps that the act's own obligation logged.
  It finds those steps by the place in the file where the rule's action is written, and by the order in which the obligations were entered.
  This works as long as every obligation of the rule that was still waiting when the events ran out is still in force.
  It stops working when one of them is gone.
  Here is a case.
  A rule `guarded` is used for Alice and for Bob, in the two alternatives of an `ROR`, and for Alice again in an `RAND` beside that `ROR`.
  The second use for Alice has to be written with different arguments from the first.
  Written the same way, the evaluator applies the rule once and treats the two as one duty, so the case does not arise (see [What an open combination lists](consequences.md#what-an-open-combination-lists)).
  The three obligations are written at the same place.
  Bob does his act, and that meets the `ROR`.
  Alice's alternative in the `ROR` goes with it, but it was still waiting when the events ran out, so its step stays in the log.
  The log now has two such steps at that place, and only one obligation is in force.
  The list cannot tell which of the two steps belongs to it, and it does not guess.
  It looks instead at the steps at that rule that name the act's party.
  When the party is not worked out yet, it looks at all the steps at that rule.
  What it says then depends on what those steps give:
  - When they all give the same reason, it lists the act with that reason.
  - When they say that the act was by the wrong party, it has no reason to give.
    The act was built with its own obligation's party, so "wrong party" cannot be the whole story.
    It lists the act under **What could not be tried**, and says that the act was built with that party and was not taken as that party's.
  - When they give different reasons, it lists the act under **What could not be tried**.
    It says that no obligation took the act, and that it cannot tell this act's obligation from another of the same rule.
- **A tick that reveals no expiry is not reported as a deadline.**
  The list works out the deadline it ticks past, and holds that arithmetic to what the machine does with the tick.
  If the machine shows no expiry, the tick is listed under **What could not be tried**, and no date is printed for it.
- **When every alternative of an `ROR` is breached, the list shows the one breach the evaluator reduces them to.**
  Take an `ROR` whose alternatives each end in a `BREACH` that the rule declares.
  Once both deadlines have passed, `l4 run` gives one breach, as [RAND and ROR](consequences.md#rand-and-ror) says: the later of the two, and the right-hand one when they are at the same time.
  A declared breach carries no time, so two of them count as at the same time, and the `ROR` reports the right-hand one.
  The list shows that breach and no other.
  The example file for [two rules side by side](#two-rules-side-by-side) has this rule as `either, breach each`, and its second trace passes both deadlines.
  Under **Standing** the list says:

  ```text
  Standing: BREACHED — Landlord is in breach — "no repair".
  ```

  Nothing is left that could meet the contract, so it is not in progress, and the list never says that the contract stands.
  A tick that leads to this position is listed under **What would put someone in breach**.
  If one alternative of the `ROR` is still open, the contract stands by it, and the lost ones are listed as `no longer available`; see [With three or more alternatives](#with-three-or-more-alternatives).
  An `RAND` that has such an `ROR` as one of its parts cannot be met either: the evaluator reduces it to a breach too, and the list offers no act or tick, because none would change it.

- **Each candidate is a full run, and so is the position.**
  The list runs a `#TRACE` once as written, and once more for every act and every tick it tries.
  A trace of _n_ events with _k_ obligations in force and _d_ distinct deadlines is at most _1 + k + d_ runs, the first of _n_ events and each of the others of _n + 1_.
  Nothing is cached between them.
  The party and the act of each of the _k_ obligations are also worked out once, so one that is slow to compute is paid for once more for each obligation.
  The list has no time limit: a rule, a party or an act that never finishes evaluating makes `l4 lts` never finish, and only the evaluator's limit on nested calls stops one that nests without end.
- **A contract that reaches an outbound call makes it in every run.**
  A rule that reaches `FETCH`, `POST` or an LLM call makes that call in each run that gets there, as `l4 run` does, so one `#TRACE` can make it several times.
  In the worked example above, with one obligation in force and one deadline, that is three runs.
  This matters when the call has a side effect or a cost.
- **Contract time is a number.**
  A `#TRACE` starts at a number, and so does every instant the list prints.

## Related pages

- [Regulative rules](README.md), and [Testing with #TRACE](README.md#testing-with-trace)
- [Deadlines and consequences](consequences.md): `WITHIN`, `HENCE`, `LEST`, `RAND`, `ROR`
- [EVENT](EVENT.md): events and `WAITUNTIL`
- [DEONTIC](DEONTIC.md): the type of a rule
- [The `l4` command line](../../tutorials/getting-started/l4-cli.md)
