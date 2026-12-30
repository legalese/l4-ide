# What is owed now: `l4 lts`

You have a contract written in L4, and a record of what has happened so far — who did what, and when. The question a party asks at that point is not "what does the contract say" but:

> **Given what has happened, what do I owe right now, what would discharge it, and what would put me in breach?**

`l4 lts` answers that question as a plain list. It reads every `#TRACE` in a file — a trace is a contract plus the events that have happened to it, as taught in [Testing with #TRACE](README.md#testing-with-trace) — and for each one it prints:

1. **where the contract stands** — still in progress, fulfilled, or breached;
2. **what is owed now** — by whom, to do what, by when;
3. **what would discharge it** — which act, done now, ends the contract fulfilled;
4. **what would put someone in breach** — usually, the deadline passing;
5. **what would move things along** without ending anything;
6. **the next deadline**.

Every one of those answers comes from **running the contract**. The list does not read the rule and guess what a `MUST` or a `SHANT` means; for each thing that could happen it appends that event to the trace, runs the whole contract again, and reports what came out. (The name, for the curious: the view it belongs to is the contract's **"labelled transition system"** — its positions and the moves between them — and this list is one rendering of it: one position, and the moves one step ahead of it. [`l4 explore`](explore.md) renders all of it, every position the contract can reach, as text, as JSON or as a GraphViz picture.)

**Status (2026-09-15):** built. The command, the `--steps` history, `--json`, and `--contract` all run; the outputs below are pasted from a real run, and the three corpus files it is pinned on are in `jl4/examples/lts/expected/`.

## A worked example

**Example file:** [lts-list-example.l4](lts-list-example.l4)

A sale. The seller must deliver within three days; once delivered, the buyer must pay 100 within seven days, and if the buyer misses that, a late price of 120 is owed within fourteen more. The seller delivered on day 2.

```l4
saleContract MEANS
  PARTY Seller
  MUST delivery
  WITHIN 3
  HENCE (
    PARTY Buyer
    MUST payment EXACTLY 100
    WITHIN 7
    LEST (
      PARTY Buyer
      MUST payment EXACTLY 120
      WITHIN 14
    )
  )
  LEST BREACH BY Seller

#TRACE saleContract AT 0 WITH
  PARTY Seller DOES delivery AT 2
```

Run it:

```bash
l4 lts lts-list-example.l4
```

What comes back, exactly:

```
saleContract — after 1 event, the clock stands at 2 (the #TRACE on line 27)
    PARTY Seller DOES delivery AT 2
  Standing: in progress.

  Owed now:
    - Buyer MUST payment OF 100 — due by 9 (7 from now)

  What would discharge it (the contract ends fulfilled):
    - Buyer does payment OF 100 now (at 2) → fulfilled

  What would move things along (neither ends nor breaches it):
    - nothing happens by 9 (the clock reaches 10) → then:
          · Buyer MUST payment (EXACTLY 120) — due by 23 (13 from now)

  Next deadline: 9 (Buyer: payment OF 100)
```

Reading it from the top:

- **The heading** names the contract, counts the events, and says where the **contract clock** stands — the time of the last event, here day 2. Every "due by" below is on that clock. The events themselves are listed under it, as written in the file.
- **Standing** is the one-word answer: _in progress_, _FULFILLED_, or _BREACHED_ with who and why — or, if the contract could not be run, _could not be worked out_ with the reason.
- **Owed now** is the list of obligations in force. There is one: the buyer must pay 100, due by day 9 — that is 7 from now, because the seven days started when the seller delivered on day 2. The act is written out as it would be done (`payment OF 100`): where the rule says `EXACTLY n` and `n` is defined elsewhere, the list looks `n` up and prints the number, so you do not have to.
- **What would discharge it** lists the acts that, done now, end the contract fulfilled. Paying 100 does.
- **What would move things along** lists what changes the position without ending it. Here, if nothing happens by day 9, the buyer is not yet in breach: the late-price clause takes over, and the buyer owes 120 by day 23 — its `WITHIN 14` counts from the deadline that was missed (day 9), not from the day the miss was seen (see [LEST](consequences.md#when-the-next-clock-starts)). The list prints what would be owed after that ("then:").
- There is no **What would put someone in breach** section, because in this position nothing does — the late-price clause catches the missed deadline. In the tenancy example below, whose rule ends in `LEST BREACH`, the deadline passing does breach, and the section appears.
- **Next deadline** is the soonest date anything is due, and whose it is — counting only the deadlines the list could confirm by running the contract past them. If an obligation has a deadline the list could not work out, the line says so and names it, rather than quietly leaving it out: `Next deadline: 9 (Buyer: payment OF 100) — not counting Seller: delivery, whose deadline is not known here`.

## The sections, and when each appears

A section is printed only when it has something in it (**Owed now** is the exception: while the contract is in progress it says `nothing` rather than vanishing). The full set:

| Section                               | What it lists                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| ------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Owed now**                          | every obligation, permission and prohibition in force: who, `MUST`/`MAY`/`SHANT`, the act, and the due date. Under an `EVERY`, which group the member belongs to (see below). Also, marked as such, what is not in force but still part of the position: an obligation `not yet started`, one `in breach`, and, under an `ROR` that runs its sides one after the other (see [`--steps`](#--steps-what-the-contract-did-with-each-event)), an alternative already lost, marked `no longer available`. An ordinary `ROR` drops a lost alternative, and the list does not show it; if the lost alternative ended in a `REFUSE`, the list shows that refusal as `not yet started` |
| **What would discharge it**           | an act that, done now, ends the contract fulfilled. Where the rule leaves a value to the party (`MUST Pay … amount`), this is a SET of acts — "with any `amount`" — and the two lines under it say so and name the one act that was run to check it                                                                                                                                                                                                                                                                                                                                                                                                                           |
| **What would put someone in breach**  | an act, or a deadline passing, that ends the contract breached — with who is blamed and what they missed                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| **What would move things along**      | an act, or a deadline passing, that leads to a new position — and what would be owed there                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| **What the contract would pass over** | an act the contract does not take: it is not the awaited act, not this party's to do, or its `PROVIDED` condition does not hold. Nothing changes. The reason is the one the contract gave for that party's own obligation, even when another obligation looked at the act first.                                                                                                                                                                                                                                                                                                                                                                                              |
| **What could not be tried**           | a shape the list can name but cannot run — see [Limits](#limits)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| **Next deadline**                     | the soonest due date among everything owed, and whose it is; any obligation whose deadline could not be confirmed is named on the same line                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |

The things the list tries are exactly the obligations' own acts (each one, done now by the party who owes it) and, for each distinct deadline, the clock running just past it with nothing happening — one unit past (contract time counts in whole units, so the clock reaches 4 to pass a deadline at 3, even when another deadline falls at 4: a deadline is passed only when the clock is later than it). Only when two deadlines are less than a unit apart, which a contract whose numbers are whole does not have, does the clock go half-way to the next one, and a line can then read `the clock reaches 7.5`. Before 2026-11-22 it went half-way whenever the next deadline was less than two units away. That is what "what could happen" means here; it is not every conceivable event.

## Acts the rule leaves open

A rule often does not name the act exactly. `PARTY B MUST return` leaves the whole act to B; `MUST Pay (EXACTLY t) (EXACTLY theLandlord) amount` leaves the sum; `MUST payment price PROVIDED price >= 20` leaves the price but tests it. In each case what discharges the obligation is not one act but a **set** of them, and that is what the list prints:

```
  What would discharge it (the contract ends fulfilled):
    - B does anything now (at 10) → fulfilled
      this obligation's pattern matches any act by B: the rule binds `return` rather than naming an act
      the verdict above is one act's, not the set's: `return` = delivery was replayed, and another member may end elsewhere
```

Three things are being said, and it is worth keeping them apart:

1. **the set** — "anything", "with any `amount`", "with any `price` for which `price AT LEAST 20` holds". This comes from the rule's own text: a name in that position is filled in by the event, and a `PROVIDED` condition that mentions it is the only thing that narrows it.
2. **the verdict** — `→ fulfilled`. This is the contract's own answer, and it is an answer about **one** act: the list picked a value, ran the whole trace again with that act appended, and reports what came back.
3. **which act that was** — the last line. The value is never invented: it is the other side of the condition when there is one (`price AT LEAST 20` → 20), else the simplest value of the type the rule declares for that place (`0` for a number, the first choice of a `DECLARE … IS ONE OF`), else, for an act the rule leaves open entirely, an act the file's own `#TRACE` already writes.

If the contract turns out not to take the act the list picked — a `PROVIDED price GREATER THAN 20` is not satisfied by 20 — then nothing has been shown about the rest of the set, and the line moves to **What could not be tried** saying exactly that. The same happens when no value could be built at all.

**The heading above the line is the verdict's, and the verdict is one act's.** This is what the last line means by "not the set's", and it is worth spelling out, because the two most useful cases are ones where the rest of the set goes somewhere else:

- **The continuation reads the value.** `jl4/examples/ok/contracts.l4` writes `MUST payment price PROVIDED price >= 20 … HENCE (IF price = 20 THEN FULFILLED ELSE PARTY B MUST return WITHIN 10)`. Every price of 20 or more matches the rule; only 20 discharges it, and 21 leaves B owing `return`. The list runs 20, so the line sits under **What would discharge it** — truthfully about 20, and about nothing else in the set.
- **Another rule forbids a member.** A `MUST ret` whose act the rule does not name sits beside a `SHANT bad`; the set "any act by B" contains `bad`, and `bad` breaches. The reach line says _this obligation's_ pattern, because that is the only rule it was read from; the list's other sections are where the rest of the position is.

If you need the set's answer rather than one member's, write the members you care about as `#TRACE`s and read them. That is the same advice as anywhere else in this manual: the list offers acts, and a trace is how you ask about a particular one.

## Groups: the barrier and the fork

When an obligation is written with [EVERY](EVERY.md), every member of the group owes it at once, and the list says how they relate. `jl4/examples/bpmn/tenancy.l4` holds the reference pair — three tenants who must each sign (a **barrier**: the landlord's delivery waits for all of them), and three who must each pay (a **fork**: each payment earns its own receipt). The file has no `#TRACE`, so the list is asked for each rule at its outset with `--contract`:

```bash
l4 lts tenancy.l4 --contract "the tenancy" --contract receipts
```

For the barrier, the group is announced on each member's line, and one extra line says what the group is waiting for:

```
  Owed now:
    - Tenant OF "Alice" MUST Sign OF (Tenant OF "Alice") — due by 14 (14 from now) (one of 3 who must all act before the next step)
    - Tenant OF "Bob" MUST Sign OF (Tenant OF "Bob") — due by 14 (14 from now) (one of 3 who must all act before the next step)
    - Tenant OF "Carol" MUST Sign OF (Tenant OF "Carol") — due by 14 (14 from now) (one of 3 who must all act before the next step)
    - the next step is held back until all have acted: 0 of 3 have
```

and the deadline passing breaches — the rule says `LEST BREACH` without naming anyone, and the list says so rather than guessing:

```
  What would put someone in breach:
    - nothing happens by 14 (the clock reaches 15) → the contract is in breach (no party is named)
```

while one tenant signing does not end anything — it moves the count to 1 of 3:

```
  What would move things along (neither ends nor breaches it):
    - Tenant OF "Alice" does Sign OF (Tenant OF "Alice") now (at 0) → then:
          · Tenant OF "Bob" MUST Sign t — due by 14 (14 from now) (one of 3 who must all act before the next step)
          · Tenant OF "Carol" MUST Sign t — due by 14 (14 from now) (one of 3 who must all act before the next step)
          · the next step is held back until all have acted: 1 of 3 have
```

For the fork there is no "held back" line, because nothing waits: each member's line says so, and each member's act would start that member's own next step. Here the rule leaves the sum to the tenant, so what moves that member's branch along is a set of acts rather than one — see [Acts the rule leaves open](#acts-the-rule-leaves-open):

```
  Owed now:
    - Tenant OF "Alice" MUST Pay OF (Tenant OF "Alice"), theLandlord, amount — due by 7 (7 from now) (one of 3, each with a next step of their own)

  What would move things along (neither ends nor breaches it):
    - Tenant OF "Alice" does Pay OF (Tenant OF "Alice"), theLandlord, amount, with any `amount` now (at 0) → then:
          · theLandlord MUST Receipt theLandlord t amount — due within 5 from now
          · Tenant OF "Bob" MUST Pay t theLandlord amount — due by 7 (7 from now) (one of 3, each with a next step of their own)
          · Tenant OF "Carol" MUST Pay t theLandlord amount — due by 7 (7 from now) (one of 3, each with a next step of their own)
      this obligation's pattern matches any `amount`: the rule binds it and does not test it
      the verdict above is one act's, not the set's: `amount` = 0 was replayed, and another member may end elsewhere
```

The full output for both, taken with `--steps`, is the golden `jl4/examples/lts/expected/tenancy.txt`.

## `--steps`: what the contract did with each event

The list is about **now**. Add `--steps` and it also prints the history: one line per look the contract took at an event, contract clock first, in the order the contract took them. The parts of a contract are run in step: each event is offered to every part that still waits, left to right, before the next event is offered to any, so the lines go event by event. That holds for the two parts of a `RAND` and of an `ROR`, and for the members of an `EVERY`. (An `ROR` with a part that reads an input that is not known runs one part after the other, and its lines do too. A part that can reach a `REFUSE` does not make it so: the refusal is held, the part that refused takes no more events, and the other part goes on.) From the first trace of [every-run-example.l4](every-run-example.l4), where three tenants sign on days 1, 2 and 9 and the landlord delivers on day 13:

```
  Steps, in order:
    at 1: Tenant OF "Alice" does Sign OF … at 1; Tenant OF "Alice" MUST (member 1 of 3) — done; on to what follows (1 of 3 have acted; the shared next step waits for the rest)
    at 1: Tenant OF "Alice" does Sign OF … at 1; Tenant OF "Bob" MUST (member 2 of 3) — not this party's event; passed over
    at 1: Tenant OF "Alice" does Sign OF … at 1; Tenant OF "Carol" MUST (member 3 of 3) — not this party's event; passed over
    at 2: Tenant OF "Bob" does Sign OF … at 2; Tenant OF "Bob" MUST (member 2 of 3) — done; on to what follows (2 of 3 have acted; the shared next step waits for the rest)
    at 2: Tenant OF "Bob" does Sign OF … at 2; Tenant OF "Carol" MUST (member 3 of 3) — not this party's event; passed over
    at 9: Tenant OF "Carol" does Sign OF … at 9; Tenant OF "Carol" MUST (member 3 of 3) — done; on to what follows (3 of 3 have acted; the shared next step waits for the rest)
    at 9: the group — everyone has acted; the shared next step begins
    at 13: Landlord OF "Ms Ng" does Deliver OF … at 13; Landlord OF "Ms Ng" MUST — done; on to what follows
```

Each line reads: the clock; the event looked at; whose obligation looked at it; what it decided. The same event appears once per obligation that looked at it — Alice's signature on day 1 is "done" for Alice and "passed over" for Bob and Carol — so the count of lines is not the count of events. The clock at the start of the line (`at 2:`) is the time the obligation had in hand when it looked — the last event it had seen — and the event's own time follows it, so a line can read `at 2: the event at 20; … deadline 14 passed without the act`: the obligation, last updated on day 2, looked at an event from day 20 and found its deadline gone. A line ending `[the same event, offered a second time]` is a look at an event that had already been looked at further up the same chain and handed on: by an obligation whose deadline that event showed to be missed (its `LEST` is handed the event that revealed the miss), or by a member of a group whose own window that event ended (a `LEST` on the `ONCE` line is handed the event that showed that the group's deadline had passed). It is the same event, not a new one; count it as none.

Some things about this history are worth knowing:

- A party is named in full — `Tenant OF "Bob"`, the same words the **Owed now** lines use — once the contract has looked at every part of it. Comparing it with an event's party is the first thing an obligation does with an event that is in time, and that comparison looks at the parts in order and stops at the first one that differs. So a line that looked at an event names who looked when the two parties matched, or when they differed only in the last part — which is every case for a party with one part, like the `Tenant OF "Bob"` here — and names who acted where the contract got as far as looking at them (an expiry is found from the event's time alone, so that line says only `the event at 20`). A party with several parts, say `Tenant OF "Bob", 40`, whose first part already differed from the actor's, is shown as `Tenant OF …, …` on that `not this party's event` line and on the `still waiting` line after it, because its later parts were never looked at. An act shown as `Sign OF …`, or a party shown as `Tenant OF …`, is one the contract had not fully looked at when the step was recorded (an act is only unpacked as far as the rule's pattern needs; a party is looked at only when an event arrives): the log writes down what the contract had in hand at that moment, and does not go and fetch the rest. A `still waiting` line before any event has arrived is the usual case of a party still shown as `Tenant OF …`; there, the **member number** (`member 2 of 3`) is what tells the members apart, and the events are listed in full under the heading.
- A party the rule writes as a constructor that takes nothing, such as `Buyer`, is a value from the start, so a line names it as it is, before any event and after. A party the contract has not looked at at all, written in the rule as a name or an expression, is written **as the rule wrote it**, and marked so: `theLandlord (as written; not yet resolved) MUST — deadline 15 passed without the act; that is a breach`. That happens when a rule names its party by a defined name (`PARTY theLandlord`, where `theLandlord MEANS Landlord OF "Ms Ng"`) and the obligation runs out of time with no `LEST` to go on to (a plain `LEST BREACH` on one party's `MUST`, `SHANT` or `DO` counts as none, since 2026-12-09): the deadline is found from the event's time alone, nothing ever compares the party, and the log writes down what it has, which is the name in the rule. The same wording appears on a `still waiting` line before any event, for the same reason. The marker matters: `theLandlord` on that line and `Landlord OF "Ms Ng"` on the **Standing** line above it are one party under two spellings, not two parties, and a line without the marker — `Landlord OF "Ms Ng" MUST — …` — is one where the contract did look. (Since 2026-09-19; before that the line read `(party not yet known) MUST — …`, which still appears where a breach lists the several obligations it names, since those come from the breach itself rather than from a rule's line.)
- `in another run`, after the clock, marks a step of a run that this contract needed and that is not its own: an `EVALTRACE` in a `PROVIDED`, or the earlier `EVALTRACE` that the contract, or one of its next steps, goes on from. That run has a clock and events of its own, so `at 7, in another run: …` can stand above `at 1: …`. The rest of the list takes no notice of these steps. (Since 2026-12-24; before that they were not marked, and could move the clock of the whole list.)
- `at —` marks a step with no clock. Four steps have none: a look before any event has arrived; the moment two parallel parts of a contract are combined — a `RAND`/`ROR`, or the members of an `UPON EACH` fork, which the contract runs as parallel parts; a `BREACH` the rule declares outright (`LEST BREACH BY Seller`, say; a plain `LEST BREACH` on one party's `MUST`, `SHANT` or `DO` is not one, because it means what leaving the `LEST` off means), which is a verdict, not a look at an event; and a group with no `LEST` of its own whose member ended without a time — a member's permission lapsed, or a member's own `LEST BREACH` fired. (A group whose member missed a deadline is clocked at the moment the miss was seen when the group has no `LEST`; a group with a `LEST` of its own is clocked at the deadline the member missed, which is when its `LEST` starts — so the second trace of `every-run-example.l4`, where Carol never signs and the landlord's event on day 20 reveals it, reads `at 14: the group — a member did not come through; on to the fallback` — the golden `jl4/examples/lts/expected/every-run-example.txt` has it.)

## `--json`

`--json` prints the same answers as JSON, one object per trace, for a program to read. The keys are the section names: `standing`, `owed`, `discharging`, `breaching`, `advancing`, `passedOver`, `untried`, `nextDeadline`, `deadlineNotKnown` (the obligations the "not counting" clause names; usually empty), plus `contract`, `line`, `events`, `clock`, `format`, and, with `--steps`, `steps`. The golden `jl4/examples/lts/expected/contracts.json`, taken with `--steps`, is a complete specimen.

Two rules make it safe to switch on:

- **Every value a program would branch on is a fixed token, never a sentence.** The sentences are the plain listing's; here they appear only under `why` and `reason` fields kept for a human reading the file. The tokens, by key:
  - `format`: `1`. Bumped if a key or token below ever changes meaning; a consumer should check it.
  - `standing.status`: `inProgress` · `fulfilled` · `breached` (with `breach`) · `notEvaluated` (with `why`).
  - `owed[].kind`: `owed` (with `party`, `modal`, `action`, and `dueBy`/`dueWithin`/`remaining` as known; `dueAnchor` beside `dueWithin` when the rule's `WITHIN` counts from an anchor, `THE JOIN`, `THE DEADLINE` or `THE ARMING`, rather than from now; `dueBefore` for a `BEFORE` date; and, while a window with an opening edge has yet to open, `opensAt` on the contract clock — or, before the first event, `opensAfter` with the `AFTER` as written and `opensAnchor` when it names one; an ending line is listed as an act that somebody may do, with `ending`: `endsThePart`, `setsTheLastDay` or `withdrawsTheNotice`) · `lastDay` (the last day of an [`EXPIRES`](UNTIL.md) that is counting, with `dueBy` and `remaining`) · `heldBack` (with `done`, `total`, `until`: `allHave`) · `notStarted` (with `source`) · `inBreach` · `lapsed` (both with `breach`; an ordinary `ROR` drops a lost alternative, so `lapsed` appears only under an `ROR` that runs its sides one after the other, as under **Owed now**).
  - `modal`, wherever it appears: `MUST` · `MAY` · `SHANT` · `DO` — the keywords.
  - `owed[].group.join`: `barrier` · `fork` · `none`.
  - A candidate event's `kind`: `act` (with `party`, `action`, and `at` when it could be tried) · `tick` (with `deadline`, `whose`) · `noTick` (a deadline the list could not confirm; `whose`).
    - **Since 2026-09-21, an act whose rule binds a name carries `bound` and its `action` is the shape the list actually ran.** `bound` holds `binds` (the names, in source order), `scope` (`wholeAction` · `argument`) `witness` (`name`/`value` per binder, null when none could be built — the reason is then on the `untried` entry's `why`), and `constraint` (the `PROVIDED` guard's text, present only when the guard names a binder). `format` is unchanged at `1`, because no key means anything new, but two values a consumer may have keyed on did move: such a candidate's `action` reads as the instantiated shape (`"Pay OF (Tenant OF \"Alice\"), theLandlord, amount"`) where it used to read as the uninstantiated pattern, and it now carries `at`, because it was run rather than refused. Both are visible in `jl4/examples/lts/expected/tenancy.json` and `contracts.json`.
  - `passedOver[].reason`: `guardFalse` · `tooEarly` (with `opensAt`: the act came before the window's [`AFTER`](AFTER.md) opened, and counts for nothing) · `wrongAct` · `wrongParty` · `noTaker`.
  - `steps[].event.kind`: `act` (with `party`, `action`) · `clock` (the contract's own clock running on).
  - `steps[].norm`: `party` (the party as the contract has resolved it; null until it has looked), `modal`, `activation` (the _n_-th entry into that rule's line in this trace), and under an `EVERY` `member` and `of`. When `party` is null and the rule wrote its party as an expression, `partyAsWritten` carries that expression's text (`"theLandlord"`) — the spelling in the rule, which is not the resolved party and does not compare equal to one (added 2026-09-19; `party`'s meaning is unchanged). A party the rule writes as a constructor that takes nothing is known from the start, so its `party` is its name and it has no `partyAsWritten`.
  - `steps[].outcome.what`: `waiting` · `partyMismatch` · `actionMismatch` · `guardFailed` · `earlyAct` (with `opensAt`) · `matched` · `expired` · `breached` (with `by`, `names`, `anchor`; each of `names` says `named` — whether the rule's `BREACH BY` named anyone — beside `party`, which is null until the contract has worked out who) · `joined` (with `operator`: `and`/`or`; `result`: `fulfilled`/`breached`/`pending`; `winner`: `left`/`right`/`both`, null while pending — for a breached join, the side whose failure fixes the compound's instant, `both` when they failed at the same instant; `tieBreak`, always `false` since no position breaks a tie; and, for a breached join, the same `by`, `names`, `anchor` as `breached`) · `joinReleased` · `joinExpired` · `joinFailed` · `joinStalled`. Where a step moved on, `then` is `hence` · `lest` · `breach`.
  - `steps[].join.kind`: `barrier` (with `done`, `total`) · `fork` (with `member`, `total`).
  - `steps[].scrutiny`: `consumed` · `witnessedOnly` · `reoffered` · `noEvent`.
  - `steps[].anotherRun`: `true` on a step of another run that this one needed (below, under `--steps`), and absent otherwise.
- **Times are JSON numbers on the contract clock.** A time that is not a terminating decimal (a third of a day) is rounded to a double; the plain listing prints it exactly.

## `--contract NAME`

A file with no `#TRACE` has nothing to list.
`--contract NAME` lists the rule called `NAME` at its outset — before anything has happened — exactly as a `#TRACE NAME AT 0 WITH` with no events would, without editing the file.
Write the name without its backticks (`--contract "the tenancy"`), repeat the option for several rules, and note that only a rule that takes no inputs can be listed this way.
The rule can be at the top level or under a `§` heading, at any depth, and is found as [`l4 explore --contract`](explore.md) finds it.
(Before smucclaw/l4-ide#1106 `l4 lts` looked only at the top level, and a rule under a heading was refused as `no top-level rule named …`.)
When two sections each have a rule of that name that takes no inputs, both commands refuse the bare name and exit 1, listing each candidate by its qualified name and line and saying how to pick one: a `#TRACE` with the qualified name in the file, or another name for one of the rules (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings).
Where every rule of the name is positively no contract, the refusal gives each rule's type and line in place of the spellings and the way to pick one (decided by Claude 2026-11-30, pending Meng's review).
A rule at the top level wins over one of the same name under a heading of its own type, as the language reads a mention of it (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings).
The rest is decided by Claude 2026-11-30, pending Meng's review: a single rule that the checker's type shows is no contract, a number for example, is refused with its type, ``--contract: `NAME` is not a contract: its type is NUMBER (line 10).``; and where several rules have the name, the top-level one wins only when it is the only one at the top level and every rule of the name declares a contract type, the same one, and anything else is refused, as the language calls the name ambiguous or reads it by a type this lookup cannot compare (two rules at the top level, a top-level contract beside a number, a top-level contract beside a section's of another `DEONTIC` type).
[`l4 explore`](explore.md) gives the refusal and the shapes in full, under "Two rules of one name".
An unknown name is an error, not an empty list: ``--contract: no rule named `NAME` that takes no inputs``, in `l4 explore`'s words, and the exit status is 1.

## Limits

State plainly, because a reader will find them anyway:

- **The list tries the obligations' own shapes, not every event there could be.** What it puts under "discharge", "breach" and "move things along" is exact for the acts it tried — each verdict is the contract's own — but the shapes come from reading the position, before the contract has been asked whether it would take them. So a shape can be listed and then turn out to be passed over (that is what the **pass over** section is for), and an event nobody's obligation names — a payment of the wrong amount, an act by a third party — is not listed at all, although it would still move the clock. In the language of the design document this is the enabled set as an **over-approximation** (`specs/todo/lexipedia-superset/LTS-VISUALISER.md` §1.1b, loss G9): "no listed act breaches" is sound; "nothing else could" is not something the list says.
- **A passed-over act has the reason of the obligation it was built for.**
  One rule used for two obligations (`` `pays` alice 3 RAND `pays` bob 5 ``) writes both at one place in the source, so the place does not say which of them passed an act over, and neither does the party's name: two uses can be for one party, or for parties that print alike.
  The list finds the contract's own step for each obligation in force by the place and the entry into it, and reads the act's reason from that step: the last it gave, which is its reason for the act and not for an event earlier in the trace.
  Where the steps do not single the obligation out and the obligations of the place give different reasons, the act is listed under **What could not be tried**, with a sentence saying that no obligation took it and that the list cannot tell this act's obligation from another of the same rule.
  An act whose own obligation's step says that the party did not match, though the act was built with that party, is listed there too, and is not given the reason "not this party's to do".
  Before legalese/l4-ide#1291 an act could be given the reason of another obligation of the same rule: in the example, bob's act was passed over as "not this party's to do", where bob's own condition did not hold.
- **A contract that can end lists its endings among what is owed.**
  For a contract under [`UNTIL` or `EXPIRES`](UNTIL.md), "Owed now" also has a line for each act that can end it, "(this ends the part under UNTIL)", one for the last day, `the last day — 75 (35 from now)`, and one for a notice that can still be given, "(this sets the last day)".
  Nobody owes any of these.
  A [lasting duty](../libraries/lasting.md) that is in order is listed as a `MAY` of the liable person that nobody can use.
  Its deadline is the day on which the cover ends or the last day of the duty, whichever is first, and "Next deadline" gives that day; with neither, there is no deadline.
- **An act the rule leaves open is answered for the SET, on the strength of ONE act.** `MUST payment price PROVIDED price >= 20` is listed as "with any `price` for which `price AT LEAST 20` holds", and the verdict beside it — fulfilled, breached, or a new position — is the contract's answer for the single act the list ran, not for every value at once. That the rule accepts any value in that place is read off the rule; that the act does what the line says is read off the run. See [Acts the rule leaves open](#acts-the-rule-leaves-open) for how the value is chosen. Two cases still land under **What could not be tried**: the value the list picked was passed over by the contract (a `PROVIDED price GREATER THAN 20` is not met by 20), and no value could be built at all. Both say so in the line.
- **An act that names a value the rule was handed or defines is tried with the value.**
  A rule can take what has to be done, or a part of it, as an input (`MUST pay price`, or the whole act as an input), compute it from one (`MUST pay (price PLUS 50)`), or name it in a `WHERE` (`MUST pay (y PLUS 1) … WHERE y MEANS 41`).
  A member's `Receipt theLandlord t amount`, owed to a tenant whose own payment fixed `amount`, names a value too.
  The contract has not looked at such a value until an event is compared with it, and the list does not wait for that: it reads each name back, as it reads a party, and works the act out where it needs nothing but the file to do so.
  The act is then listed with its value (`pay OF 1050`, `Receipt OF (Landlord OF "Ms Ng"), (Tenant OF "Alice"), 100`), "Owed now" shows it the same way, and the act is tried like any other.
  A number with no terminating decimal is listed as the division it is (`pay OF (2 DIVIDED BY 7)`), wherever it comes from, because written as a number it would print through a `Double` as another number (`0.2857142857142857`), and the contract passes that one over.
  One that terminates (`0.3`) is listed as the number.
  A call that reads a ledger, the clock or the world outside the file, or a rule that does, is not worked out before the run: the act is tried with the expression the names were read back as, and the run works it out as it goes.
  `jl4/examples/lts/act-input.l4` has an input, a computation over one, a whole act handed over as an input, and the three that stay untried.
  The service's `/position` and the durable ledger work nothing out (`literalOnly`), so they still list every such act with "the action binds …".
  Before legalese/l4-ide#1415 the list tried such an act only once an event had made the contract work its value out, and listed the others with that sentence, which says that the act "binds" a name when it is only a name the rule holds.
  It is not the contract's own error text, which the list never shows for this: "Internal error: amount is not in scope" was what it printed for the receipt case until 2026-09-19, and that was a bug in the list, not in your contract.
  The name is always spelled as the rule wrote it, even for a rule under a `§` heading (`y`, not `inner.y`).
  An act that applies a function local to the rule, `pay (f 3)` with `f` an input of the rule or a function a `WHERE` defines, is refused with ``the action applies `f`, a function local to the rule, which the what-if cannot supply``; on `unstable` it still gives "Internal error: f is not in scope. Please report this as a bug." (`jl4/tests-cli/fixtures/explore-actions/local-function.l4`, measured 2026-11-25).
  A reason that comes from the replay itself, for an act it tried and could not carry on with (an assumed term whose value it needs, `TODAY` with no `TIMEZONE`), is the evaluator's own text, over its lines (legalese/l4-ide#1447).
  What the list cannot work out is listed under **What could not be tried**, with the reason, and is refused at once, not replayed:
  - a value whose working out fails (`1 DIVIDED BY 0`), or is stopped at a limit, is refused with "the value of price could not be worked out; the evaluator says: …" on one line, once for each distinct value, and is not replayed; a value that computes with an assumed term, or applies an assumed function, and that the contract has not looked at (`agreed price PLUS 1`) is not a failure, and the act is tried with its expression, which the contract answers for;
  - a function the rule holds, applied to an input or not, is refused with the sentence above;
  - a name with nothing to read back keeps "the action binds `price`, which the what-if cannot choose": a value the `#TRACE` leaves unknown (an assumed price handed on as it is), a value that holds an assumed term once an event has made the contract look at it, a value an earlier event forced that has no written form (a date), a record such an event compared only in part, a chain of rule calls deeper than 8, and a name of another rule's environment that the price handed on (a function local to that rule, a date it forced).
- **Nor can an act that reads a section's `GIVEN` that something may supply, which the contract has not worked out yet.** The list tries an act outside the run, where a `WITH` that supplied the `GIVEN` is not seen, so where a `WITH` names the `GIVEN` anywhere in the file or in any file it imports, or nothing supplies it, ``pay `the price` `` is listed under **What could not be tried** with ``the action reads `the price`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it``, and an act that reads one through a rule, whatever supplies it, with ``the action reads `the total`, which reads `the price`, …``.
  An act that reads one through a rule stays not tried even once the contract has worked the `GIVEN` out (``pay OF (`the total` OF 20)``), with the same reason, which is then less exact: the rule, called as the contract holds it, cannot be evaluated outside the run, and on `unstable` that act's reason is the evaluator's internal error.
  The cost, ruled by Meng 2026-11-29 (card S1, Explore Deadline Rulings): an act whose `GIVEN` nothing supplies, in a file in which a `WITH` elsewhere names it, is listed as not tried as well (`the plain deal` in `explore-actions/section-given.l4`, measured 2026-11-29).
  Where no `WITH` in the file, or in any file it imports, names the `GIVEN`, nothing supplies it, and the act is listed as not tried too (`jl4/tests-cli/fixtures/explore-actions/section-default.l4`).
  The service's `/position` reads acts through `enabledSet`, which holds open every read of a section `GIVEN` of the deployed file itself, with a `WITH` or without, so an act that reads one is untried in the position (card S1, Explore Deadline Rulings, condition 4, ruled by Meng 2026-11-29; pinned by `jl4-core/test/LtsListSpec.hs`, cases 9 and 9b, not measured on a running service).
  A section `GIVEN` of an imported file is not among those it holds open; where the imported file supplies the `GIVEN` with a `WITH`, the position's answer is then silently wrong (it passes the awaited act over and lists nothing as not tried), and this list, which gives the imports, lists the act as not tried (`LtsListSpec.hs`, case 9c).
  - **Each answer is a full re-run.** For every shape tried, the whole trace is run again from the start with that event appended. On a contract with many obligations in force, or a long trace, that is many runs; on the three corpus files `l4 lts` finishes in about the time `l4 check` takes — the listing adds a few hundredths of a second at most, and the wall clock is dominated by loading the file and any prelude it imports — but a large cast will be slower, in proportion to the number of obligations live at once.
- **It says nothing about _where_ in the contract you are, or about what happens _after_ the next step.** "Move things along" shows the position one event ahead, and no further; [`l4 explore`](explore.md) goes on from there, trying every move from every position it reaches. The shape of the whole contract is `l4 state-graph`'s job, and the picture that would put the position on that shape is designed, not built (the design is the same document, §1.1a; whether it is built depends on whether this list turns out to be enough).
- **Dates are on the contract clock**, a plain number that counts whatever unit the contract's `WITHIN`s count — days, in every example here. There are no calendar dates.
- **A due date is printed only when the contract confirmed it.** For an obligation that has not yet seen an event, the list works out the deadline itself and then checks its arithmetic by running the clock past it; only if the contract agrees (the deadline actually expires) is the date printed under "Owed now" and counted in "Next deadline". If the contract disagrees, the obligation reads "due within 7 from now" instead of "due by 9", and the "Next deadline" line names it as one whose deadline is not known here. A `WITHIN` that counts from an anchor rather than from now (`WITHIN 5 OF THE DEADLINE`) is dated the same way but worded as the rule wrote it — "due by 35 (WITHIN 5 OF THE DEADLINE)" — because "5 from now" would not be true of it. An obligation with no `WITHIN` at all reads "no deadline" and is not counted either way.
- **A deadline written as a name is dated when nothing in it is left to a run.**
  With `` `the refund period` MEANS 14 `` and `` PARTY Seller MUST refund WITHIN `the refund period` ``, the list works out `the refund period` with the evaluator and dates the obligation as it would `WITHIN 14`: "due by 14 (`the refund period` from now)", and "Next deadline: 14 (Seller: refund)" (measured 2026-11-25).
  Arithmetic on numbers (`WITHIN 5 PLUS 5`), a name for it, a constant from an imported file, a function applied to numbers, and an `OF` anchor written any of those ways are dated the same way.
  Before smucclaw/l4-ide#1107 only a literal number was dated, and every other spelling read "due within `the refund period` from now", with its deadline "not known here".
  What the list does not work out is listed under **What could not be tried**, with the reason: a deadline that reads an input of the rule (`GIVEN period … WITHIN period`), a name a `WHERE` or `LET` defines, or a value an earlier event carried, with the reason saying which (``the WITHIN reads `period`, an input of the rule, which the contract has not worked out yet, so its deadline is not known here``, `… a name the rule defines with WHERE or LET, …`, ``… reads `n`, a value an event carried, …``); one that reads a ledger with `RECALL`, in the `WITHIN` itself or in a rule it names, of the file or of a file it imports; one that reads a section's `GIVEN` that something may supply (a `WITH` names it anywhere in the file or in a file it imports, or nothing supplies it), or that reaches any section `GIVEN` through a rule of the file or of a file it imports, whatever supplies it (``the WITHIN reads `the period`, a section GIVEN, which a WITH can supply, …``, or, for a `GIVEN` a file it imports declares, which only a `WITH` in that file can supply, ``… `rate`, a section GIVEN of readers.l4, which a WITH can supply only inside that file, …``: worked out outside a run it would not see what the `WITH` supplied, here or through an `OF` anchor); one that reads the clock (`TODAY`, `NOW`) or the world outside the file (`ENV`, `FETCH`), itself or through a rule of the file or of a file it imports, the standard library's `` `Today serial` `` among them (``the WITHIN reads `clocky`, which reads the clock (TODAY), …``), whose answer would be the day or the environment the command ran in; one whose working out fails (`working out the WITHIN failed (Division by zero in the operation: DIVIDED BY), so its deadline is not known here`) or is stopped at `--max-steps`, with the evaluator's message.
  The exit status is 0 for all of them, as it is when one of the list's runs is stopped.
- **A start, or the stamp of an event, written as a name is worked out the same way.**
  With `` `start` MEANS 5 `` and ``#TRACE `rent` AT `start` WITH``, the list asks the evaluator what `start` is and says "the clock stands at 5", so that a `WITHIN 7` is dated "due by 12 (7 from now)", as it is when the trace says `AT 5`.
  A stamp of an event is read the same way (``PARTY tenant DOES pay AT `start` ``), and so is one that computes a number or a date serial (`DATE_SERIAL (YMD 2026 7 1)`).
  The clock stands where the run does. For a contract that has not ended that is the clock its live obligations end at: the time of the last event, in the order the run takes the events, and a `WAITUNTIL` counts as one; a trace with no event stands at its start.
  The list reads it from the run's own log, where it says "no more events; still waiting", and not from the text of the trace: an event given as a rule that names one has its time too, so has one whose time reads a ledger, which is worked out outside the run when the list works the stamp out on its own (below), and an alternative held apart from the other (an `ROR` with a part that reads an input that is not known) that was lost at an early event does not take the clock back to that event.
  A contract that ended before its last event stands where it ended, or at the time of the last event in that order if that is later: an event written after the end is looked at by nothing.
  That is where the run's clock stands: the run puts the events written with `AT`, or as `EVENT p a t`, in time order, a time written as a name by what it is, so a name that is earlier than the event above it does not move the clock back, as a number does not, and a `WAITUNTIL` stays where it is written ([A trace that starts at a number says where its clock stands](dated-traces.md#a-trace-that-starts-at-a-number-says-where-its-clock-stands)).
  Where a `WAITUNTIL` has moved the clock back, an act the list tries at that clock is earlier than an event already in the history, and the replay puts it in front of that event, as the run would: what the act leads to can then depend on the later event as well.
  Before legalese/l4-ide#1292 only a number written in place was read: a start written as a name was read as 0, the clock was wrong, a deadline was not dated, and the list said it could not try the deadline.
  A stamp that the evaluator does not work out to a number is left out, so with no other stamp to read the clock is still read as 0.
  A stamp is worked out on its own, as an `#EVAL` of it would be, and what it reads is not checked as it is for a deadline: a stamp that reads a ledger (`RECALL`), the clock, a section `GIVEN` or the world outside the file is worked out outside the run, and the run may not read it the same way.
- **A window that has not opened yet is dated from its opening.** An obligation with an [`AFTER`](AFTER.md) — `PARTY Alice MUST deliver AFTER 5 WITHIN 10`, a window from 5 to 15 — lists as "due by 15 (13 from now; the window opens at 5)" once the contract has looked at an event, and before that, worded as the rule wrote it, "due by 15 (AFTER 5 WITHIN 10)": the bare `WITHIN` counts from the opening, so "10 from now" would be false of it. An act tried before the opening is passed over — "the window has not opened yet (it opens at 5; an act before then counts for nothing)" — and `--steps` shows the look, as it shows any other. What the list does not do is offer the act _at_ the opening: the acts it tries are dated now, and now is too early.
  An `AFTER` that is a date or a name (`AFTER (YMD 2026 6 5)`, ``AFTER `five days` ``) and a `BEFORE` date are worked out as a `WITHIN` written as a name is, from the outset, where the trace starts at a date or at the serial of one.
  Until 2026-12-30 an `AFTER` of either kind was "not known here" before the contract had looked at an event, and so was a `BEFORE` date in a trace that starts at a number (legalese/l4-ide#1650).
- **An anchor that does arithmetic on an anchor word is not dated before the contract looks at an event.** An anchor on numbers is dated from the outset (`WITHIN 2 OF (1 PLUS 2)` on a fresh contract: "due by 5", measured 2026-11-25), and `WITHIN 5 OF THE JOIN` and `WITHIN 5 OF (THE JOIN)` are dated like any anchored `WITHIN`: "due by 13". But an anchor that does arithmetic on an anchor word, such as `WITHIN 0 OF (THE JOIN PLUS 5)` (the [anchor words as values](consequences.md#the-anchor-words-as-values)), or passes one to a function, is not worked out here: until the obligation has seen an event, it is listed as one "whose deadline is not known here", even though the contract gives it the same deadline as `WITHIN 5 OF THE JOIN`. The contract's own answer is not affected; only the list's date is missing. (Before smucclaw/l4-ide#1107 an anchor that called a function on numbers, such as `WITHIN 5 OF twice 2`, was not worked out either; it is now dated "due by 9", as the bullet above says.)
- **An act is listed under the party it is by.**
  A rule can take its party as an input (`GIVEN who IS A Person`, `` `pays` who MEANS PARTY who MUST pay … ``), or name it with a defined name (`alice MEANS Tenant OF "Alice"`).
  The obligation is listed with the party as the rule wrote it ("Owed now": `who MUST pay`), because that is what the rule says.
  The act is by the value the input or the name stands for, which the list works out to build the act, so it is listed as `alice does pay now`, as the breach beside it names that party, and the same in the JSON under `party`.
  An act the list could not build keeps the rule's wording, since there is no value to name.
  A party that a computation works out (`PARTY (IF … THEN alice ELSE bank)`, or a function applied to an input) is listed as the expression with its inputs filled in, since the list does not run it to the value it comes to.
- **An act is written out only when the list can.** "Owed now" prints the act as it would be done (`payment OF 100`) when every part of it is fixed by the rule; an act that leaves something to the party keeps that part by its own name, with everything around it filled in (`Pay OF (Tenant OF "Alice"), theLandlord, amount` — the tenant is known, the sum is the tenant's to choose); an act the list could read only part of is printed as far as it got (a function the rule holds, applied to the value its input was read back as: `pay OF (`with the fee` OF 1000)`). The "then:" lines under "move things along" always print the pattern, so the same obligation can appear under two spellings in one listing.
- **An input that never ends is stopped by a memory limit, 2048 MB by default, unless it outruns it.**
  The list works some inputs out before any event has made the contract look at them: the price of an act (`MUST pay price`, with `price` handed `spin 0`, where `` `spin` n MEANS `spin` (n PLUS 1) ``), a deadline written as a name, and the party of an act.
  The step limit does not stop such a loop in time: its default is 10,000,000 steps, and a loop that keeps what it passes along holds many gigabytes by then (legalese/l4-ide#1433).
  `--max-memory-mb MB` stops any one evaluation that keeps more than MB megabytes of memory, and `--max-memory-mb none` removes the limit.
  What was being worked out is listed under **What could not be tried**, with the evaluator's own message, which names the flag, with exit status 0.
  For a price that never ends, the rest of the list is as it would be; a deadline or a party that never ends is met again by the replay of every act and of every tick, so those are listed as not tried too.
  The limit counts what an evaluation keeps, as `l4 prove`'s `--max-memory-mb` does; the opt-in `--max-eval-memory-mb` counts every byte allocated, and stops the whole run.
  Where it falls depends on the compiler and its garbage collector, as the time limit's depends on the machine, so a number of megabytes is not something to pin in a test of your own: use a limit well below what a file needs and a default well above.
  The process can hold more than the limit before it is stopped: the memory is looked at every 4096 steps, and then again when it has grown by half of the limit, so a loop that grows in jumps (a text doubled at each call, a number multiplied by itself) can outrun it, and one loop that was stopped at the default had reached about 3.3 GB by then.
  The limit is read from the collector's statistics, which a program started without `+RTS -T` does not keep; `l4` has it, and a program that extends `l4` has to ask for it in its own cabal file, and says on its error output when it has not.
  On `jl4/tests-cli/fixtures/explore-memory/price.l4`, measured 2026-12-27, the list stopped after 2.4 s at a peak of 2.3 GB, where a watcher that stops a process at 2800 MB of memory had stopped the same file, without the limit, after 4 s.

## Related pages

- **[Regulative rules](README.md)** — the keywords, and `#TRACE`
- **[EVERY](EVERY.md)** — groups, the barrier and the fork
- **[EVENT](EVENT.md)** — the events a trace is made of
- **[Every position a contract can reach: `l4 explore`](explore.md)** — the whole graph of positions and moves, with a coverage line, property checks and a picture
- **[Using the l4 CLI](../../tutorials/getting-started/l4-cli/README.md)** — the other subcommands
