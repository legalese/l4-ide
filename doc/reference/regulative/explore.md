# Every position a contract can reach: `l4 explore`

A contract is somewhere at every moment: the seller still owes delivery, or the buyer owes payment by day 9, or the contract is fulfilled, or someone is in breach.
Each thing that could happen next moves it somewhere else.
`l4 lts` ([What is owed now](lts-list.md)) shows one step from one position.
`l4 explore` keeps going.
From every position it reaches it tries every move, and it stops when no new position turns up.
What you get is the map: the positions the contract can get to, and every move between them.
How much of the contract that covers is what the coverage line at the end of every run is for.

Programming language theorists call that map a **"labelled transition system"**: the positions are its _states_, the moves are its _transitions_, and each transition is labelled with what happened.
This page says **graph**.

Every move is made by running the contract, the way `l4 lts` runs it, so the graph is what the evaluator does and not a second reading of your rules.
A trace shows what happened on one path.
The graph holds the paths the rules allow, so it can answer questions that one trace cannot: whether _any_ path puts the contract in a place it should never be, and, if one does, which path, printed as a `#TRACE` you can run.

**Status (2026-10-26):** built.
The outputs below are pasted from real runs of the `l4` built from the tree this page was written in.
The dinner files behind the later sections are in `jl4/examples/explore/brief/`, with a README that records the checks they were put through.

## A first run

**Example file:** [lts-list-example.l4](lts-list-example.l4), the sale from the page on `l4 lts`.
The seller must deliver within 3 days.
Once delivered, the buyer must pay 100 within 7 days, and if the buyer misses that, 120 within 14 more.

```bash
l4 explore lts-list-example.l4
```

The file has a `#TRACE` in which the seller delivers on day 2.
`l4 explore` does not replay that trace.
It takes from each `#TRACE` only the contract and the day it starts, and explores from the outset, so the delivery on day 2 is one path among the paths it tries.
To explore from where the trace leaves off instead, give `--from-trace` ([Starting from a history](#starting-from-a-history---from-trace), below).
The day it starts is read as the clock, whatever it is: negative (`AT -5`), a sum (`AT (10 + 5)`), or a date (`AT (DATE_SERIAL (YMD 2026 6 1))`), each evaluated once.
A start that is neither a number nor a date is refused with exit 1 and says so.
(Before 2026-11-23 the explorer read only a literal number, and took any other start for 0, and a start below 0 for 0 too: its clock began later than the contract's and every deadline was measured from the wrong place; one file among the 78 in the repository's examples and docs that carry a `#TRACE` explores a different graph for it, `every/run-anchors.l4` at `AT DATE_SERIAL (YMD 2026 7 1)`, from 2 states to 3.)
(One exploration is made for each distinct contract and starting day among the file's traces.
To explore a rule no trace names, give `--contract NAME`, with `--at T` for the day it starts, 0 if left out.
A contract that is what an earlier `EVALTRACE` returned needs an `--at` no earlier than the time that call ended.
The rule can be at the top level or under a `§` heading, and it is found as [`l4 lts --contract`](lts-list.md) finds it.)

`l4 explore` does not read the time stamps of a trace's events.
From a `#TRACE` it takes the contract and the start, as above, and it chooses the instants it tries itself.
By default those are whole instants: a day is 3 or 4, and a time between two whole days, such as 3.8, is not one it chooses.
The exception is the clock where it already stands, which can be a fraction ("When", below): `AT 0.5` is explored from 0.5, and an act is tried there.
`--grid` steps by any N above 0 that you give it, and N need not be a whole number: `--grid 0.5` tries every half day as well (the section on `--grid`, below).
To reach a stamp such as 3.8 the step has to divide it, and 0.5 does not: `--grid 0.5` tries no act at 3.8 and says nothing about it, since the explorer never reads the stamp, while `--grid 0.2` does try one (measured 2026-11-24 on `jl4/tests-cli/fixtures/explore-instants/frac-stamp.l4`).
The note names such a step, one over the stamp's denominator: 0.2 for 3.8, 0.25 for 1.25.

A `#TRACE` can still write a time stamp that is not a whole number, and `l4 run` uses it as written.
So that it is not a surprise that `l4 explore` does not explore a run at such a time, `l4 run` and `l4 check` print a note (code `lint/fractional-trace-stamp`, severity Information) on each such stamp in an event: in a `WAITUNTIL`, or in the `AT` of an act.
A percentage of a number is read as the number it stands for, so `WAITUNTIL (350%)` is a stamp of 3.5 and gets the note, and `WAITUNTIL (400%)` is 4 and does not.
It is a note and not an error: nothing is refused and the exit status is not changed.
Two kinds of stamp get no note:

- a stamp that is not a literal number, such as `WAITUNTIL (7 / 2)`, has no value until it is evaluated;
- the start of the trace, such as `AT 0.5`.
  `l4 explore` reads it as its clock, so it is not a time the explorer ignores.
  It names for itself what that leaves untried: from a start of 0.5, an obligation `WITHIN 3` has its deadline at 3.5, which is not a whole instant, so the explorer tries the act at 0.5, says `an instant it needs (3.5) is not a whole number`, and exits 2 (measured 2026-11-24 on `jl4/tests-cli/fixtures/explore-instants/frac-start.l4`).

What comes back, abridged at the residuals (the contract as it stands in each state, which the next section explains):

```text
saleContract, explored from its outset at 0: 6 states, 9 transitions

s0  depth 0, residual r0
    at the outset
    ledgers: nothing kept
s1  depth 1, residual r1
    first reached by:
      PARTY Seller DOES delivery AT 0
    ledgers: nothing kept
s2  depth 1, residual r2, terminal
    first reached by:
      WAITUNTIL OF 4
    ledgers: nothing kept
s3  depth 2, residual r3, terminal
    first reached by:
      PARTY Seller DOES delivery AT 0
      PARTY Buyer DOES payment OF 100 AT 0
    ledgers: nothing kept
s4  depth 2, residual r4
    first reached by:
      PARTY Seller DOES delivery AT 0
      WAITUNTIL OF 8
    ledgers: nothing kept
s5  depth 3, residual r5, terminal
    first reached by:
      PARTY Seller DOES delivery AT 0
      WAITUNTIL OF 8
      WAITUNTIL OF 22
    ledgers: nothing kept

Transitions (9):
  s0 -> s1  PARTY Seller DOES delivery
  s0 -> s2  time passes the deadline 3 (WAITUNTIL 4)
  s1 -> s3  PARTY Buyer DOES payment OF 100
  s1 -> s4  time passes the deadline 7 (WAITUNTIL 8)
  s2 -> s2  terminal
  s3 -> s3  terminal
  s4 -> s3  PARTY Buyer DOES payment OF 120
  s4 -> s5  time passes the deadline 21 (WAITUNTIL 22)
  s5 -> s5  terminal

Residuals (6):
  r0  PARTY Seller MUST delivery WITHIN 3 HENCE (…)
  …

Coverage: 6 states, 9 transitions; frontier exhausted; nothing refused; nothing untried; 0 acts passed over; no write-only cell dropped; time by regions (whole instants: the last event, the deadline, window openings, the ties between a deadline an act starts and one already live, and one between each; the clock is not in the state); instants: 3 acts tried at 9 instants (0 ties, 3 gaps)
```

Reading it from the top:

- **A state** is a position, numbered in the order the explorer found it.
  `s0` is the outset.
  `depth` is the number of events on the shortest path that reaches it, and `first reached by` is that path, written as a `#TRACE` writes events.
  A state may be reached by other paths too; only the first is printed.
- **A transition** is one move the contract took: an act by the party who owes it, or time passing.
  `s0 -> s2` is the seller missing the delivery deadline of day 3: the explorer lets the clock run to just past the deadline (`WAITUNTIL 4`) with nothing happening, and the contract answers that the seller is in breach.
  A deadline passing is a move like any other.
- **A terminal state** is one where nothing more can happen: here `s2` (the seller is in breach), `s3` (fulfilled) and `s5` (the buyer is in breach).
  The explorer gives each one a self-loop labelled `terminal`, so that a tool reading the graph does not take it for a deadlock.
  A breach is terminal only when nothing is still waiting behind it: [one side of a `RAND` can be breached while the other is still being held to what happens next](#a-breach-with-a-part-still-waiting).
- **Positions, not paths.** `s3` is reached by paying 100 on time and by paying 120 late.
  The two histories differ, and the position they leave is the same one: `FULFILLED`.
  So the graph has one `s3`, with two arrows into it.

The graph is a picture waiting to be drawn.
`--dot` prints it in GraphViz's DOT language, and `l4 explore lts-list-example.l4 --dot | dot -Tsvg -o sale.svg` draws these six states and nine arrows (checked 2026-10-26 with GraphViz 14.1.0).
`l4 state-graph` also draws a rule, but from the text of the rule and without running it; [What the graph is not](#what-the-graph-is-not) says how the two differ.

## What a state is

Two positions are **the same state** when six things agree:

1. **The contract as it now stands**, called the _residual_: what is still owed, by whom, by when.
   In the sale above every state has its own residual.
   In the dinner example below every state has the same one, because the rule renews itself, and the ledgers tell the states apart.
   Where the residual shows a name for something the run has not worked out yet, the states also compare what the name stands for ([Names the run has not worked out](#names-the-run-has-not-worked-out)).
2. **The ledgers**, but only the cells that some rule or property reads.
   Records made with `RECORD` and `COMMIT` go into ledgers, and `RECALL` reads them back.
   A cell that a `RECALL ALL` reads is kept with its whole history, in the order it was written.
   A cell that only a `RECALL` reads is kept as its latest entry, which is all that read can see.
   Where an `ROR` has settled, that is the latest entry a `RECALL` does not skip ([RAND and ROR](consequences.md#rand-and-ror)), and where a `RECALL` skips every entry of the cell, the latest is kept all the same.
   A kept entry that a `RECALL` skips is printed with `(dropped)`, in the text and in `--json`.
   A cell nothing reads is dropped from the state and named on the coverage line.
3. **The answer of a rule with no inputs that reads a ledger and also records**, if it has been asked.
   A rule that only reads is read again once the ledger has changed (NORM-LOG-SPEC N12, option D), so its answer is a function of the ledger the state already holds, and it is not kept.
   A rule that records as well is worked out once, because working it out again would record twice, so its first answer stays and two positions that differ only in it are two states.
   A rule counts wherever it is defined, in the file or in a file it imports, however many imports away, and however it reaches the `RECALL` and the record: itself, or by calling a rule that does, of the file or of a file it imports, with its inputs in order, with `WITH`, as a genitive (``Bob's `taken by` ``), or through another rule that does any of these.
   Each path asks such a rule afresh, an imported one too, as a run of that path alone asks it.
4. **Which of the live deadlines the clock has already passed, and which of the live deadlines and window openings comes first.** The clock itself is not kept (unless you ask for `--grid`, below, which keeps it together with the instant each live deadline falls at and each window opening opens at, and when a duty was armed where its continuation can count from it), and a clock at a deadline is the same state as one before it.
   The order of the deadlines and openings is kept because the printed contract does not always say it: a deadline anchored to another (`WITHIN 3 OF THE DEADLINE`) prints the same wherever it falls.
   A prohibition in a group with a deadline of its own is due by the earlier of the two, and only one that is over by the group's deadline is kept, so the state also says which are not: `[not over at the group's deadline: Alice SHANT smoke]`.
5. **Which failure decides a breach, in a state that is in breach, and who lost a side of an `ROR` that was lost.**
   When a contract is breached by several failures, the earliest breach decides who is blamed, and failures that happened together are all blamed ([RAND and ROR](consequences.md#rand-and-ror) says how an `ROR` differs).
   A declared breach (`LEST BREACH BY …`) prints the same whichever failure came first: `BREACH BY alice BY bob` is what a contract prints whether alice's duty lapsed first, bob's did, or both lapsed together.
   So two positions that name the same parties in the same order can differ in who is blamed, and they are different states: before this was kept, the three orders were one state, and a question about who is blamed was answered for all three alike.
   `decisive` in `--json` says which ([A breached state says which failure decides it](#a-breached-state-says-which-failure-decides-it)).
   When one side of an `ROR` is lost, the contract that is left does not say who lost it, and the failures that did are named later if the `ROR` is breached at that same instant: in `(carol RAND dave) ROR erin` what is left after carol's act and after dave's is erin's duty alone.
   A state keeps those failures that fell at the clock, in full (who, what and why, where it was written, and each as many times as it happened), because only they can tie with a later failure, and the duties of the lost side that are still running, as it keeps the verdict of a breach; it did not until #1217, and the graph then blamed a party who never acted.
6. **Whose act, or whose missed deadline, led to each duty that waits**, in a file that has a `RECALL` with no owner, or a `RECORD` with none in a `PROVIDED` or a deadline.
   Those read and write the record of that party, so two positions with one residual and the same ledgers can go on differently.
   The state says so under its residual: `[RECALL and RECORD with no owner mean the record of Alice]`.
   Until 24 December 2026 the two were one state, and `--always` could say that a property holds when a run breaks it (legalese/l4-ide#1288; `jl4/tests-cli/fixtures/explore-kept-answers/who-acted-last.l4`).
   A party that is a record is written there by its fields, `Person OF "Bob", 2`, whether or not anything has evaluated them, where each field is a number or a text written out, or has been evaluated by something that read nothing: a field that read a ledger or the clock may be worked out again, and is written with its heap address.
   A party with a field that is neither evaluated nor written out is written with the heap address of each of its fields, `Person OF &145@file.l4, &146@file.l4`.
   An address is new in each replay, so such a party can give more states than the same contract with its fields written out (`computed.l4` has 20 where `computed-literal.l4` has 17), and a contract that comes round again with one can give a state for every round until something evaluates it (legalese/l4-ide#1383, `jl4/tests-cli/fixtures/explore-record-party/`).
   An address says nothing across two positions either: two different parties can print one address, and are one state when the rest of the key agrees.
   A graph whose key holds an address says so, `compared by name only: a party written by its heap address`, and exits 2 (legalese/l4-ide#1375, `jl4/tests-cli/fixtures/explore-record-party/address.l4`).

Two positions that agree on all six are merged into one, and that is what makes the exploration stop.
A contract that renews itself would otherwise never finish: each lap would be a new position.
The merge is also the one place the graph can quietly be wrong, and [the failures below](#loud-and-silent-failures) are mostly about it.

## Names the run has not worked out

A contract can refer to something the run has not worked out yet: an input of a rule it is calling, a definition under `WHERE`, a function the rule was given, or a section's `GIVEN` that a `WITH` supplies.
The residual then shows the name, and not what it stands for.
Two positions whose residuals read the same can differ in what the name stands for.

**Example file:** [explore-tender-example.l4](explore-tender-example.l4).
A buyer awards one of two bids, and must then confirm the appointment of whoever the winning bid names.
After the first bid and after the second, the contract reads the same, `PARTY buyer MUST confirm WITHIN 10 HENCE (COMMIT "appointed" IS supplier HENCE FULFILLED)`, and `supplier` is a different party in each.
The explorer keeps the two as two states, so that a property such as "the importer is never appointed" is checked against both ([Checking properties](#checking-properties)):

```bash
l4 explore explore-tender-example.l4 --contract "the tender" --always "the importer is never appointed"
```

It gives 7 states, finds that the property is violated after two acts (the second bid is awarded, and the buyer confirms), and exits 4 ([The exit status](#the-exit-status)).
The two states print the same residual, so a graph can show two states that read alike.

The explorer compares what a name stands for by reading the expression the run has not yet worked out, and what that expression names in turn.
It works nothing out to do this, because working a value out early could change what a later `RECALL` reads.
The same is done for what a breached position still waits on: what each pending obligation goes on to do after it, and the guard its act is provided on, which the `[still waiting on: …]` line does not print.
A ledger value or a rule's answer is held by what it is made of, and not by how it prints, so two numbers that differ by less than a double can tell apart are two states, and so are two constructors spelled alike.
Two definitions spelled alike (a rule of one name in each of two sections, say) are told apart in the same way, and so are the answers the checker keeps for a property.
A contract that waits for every member of a group ([`EVERY … ONCE ALL HAVE`](EVERY.md)) shows each member as waiting on `` HENCE `the join` ``, and not the line that follows the join, which can read anything the `EVERY` can read.
For such a member the states also compare where the `EVERY` is written in the file, and every value the member holds that can differ.

**How far it looks.** The explorer follows a name through at most five links.
A link is something the run still has to work out, or a function or a contract that the run holds with values of its own.
The entries of a list and the fields of a record are not links, so a long list is no deeper than a short one.
A longer chain is a value handed on from round to round of a contract that calls itself, which would be a new state every round, for ever.
**Example file:** [explore-counter-example.l4](explore-counter-example.l4).
Its rule `loop` offers the buyer a tick and goes on as `loop (n PLUS 1)`.
Past five links the explorer compares the name alone and takes the later rounds for one state.
It says so on the coverage line with `compared by name only: …`, and the graph is incomplete:

```bash
l4 explore explore-counter-example.l4 --contract "the tender"
```

It gives 8 states and 15 transitions, and exits 2 ([Loud](#loud-and-silent-failures)).

**What it costs.** The explorer compares the expression the run still has to work out, and not the value it would give, so two ways of writing one value (`1 PLUS 1` and `2`) can make two states where one would have done.
A value built up in several ways each round and never read multiplies the states at each of the five links: the rule of the counter example, changed to go on as `loop (n PLUS 1)` after one act and as `loop (n PLUS 2)` after a lapse, takes 95 states.
A guard is a condition on an act, written `PROVIDED`.
A contract whose guards read a value that differs every round has infinitely many states, and runs to a bound.
With `PROVIDED n AT LEAST 0` on its act, the counter example reaches the default `--max-depth` at 102 states, where it ends at 8 without the guard.
The same guard on the rule with two ways grows much faster: 96 states with `--max-depth 12`, and at the default depth minutes and gigabytes of memory.
Give such a contract a small `--max-depth`.

## A breach with a part still waiting

`A RAND B` is breached as soon as `A` is, and the contract is then decided: it can no longer be fulfilled.
But `B` is still held to everything that happens after, and what happens to `B` changes who is blamed.
In `jl4/tests-cli/fixtures/explore-breached/sale.l4` the buyer must pay within 2 days and the seller must deliver within 5, as the two sides of a `RAND`.
When the clock passes day 2 with no payment, the buyer is in breach, and `l4 run` shows the contract is still watching the seller: with the clock then passing day 5 as well, the blame is `BY Buyer BY Seller`.

The explorer used to call the state after the buyer's breach terminal, so that the path from it to the seller's blame was not in the graph, and a property about who is blamed afterwards was checked against a graph that did not contain the path.
It now keeps what is still waiting, and prints it with the state:

```text
r7  DEONTIC BREACHED:
      BREACH
      BY Buyer
      [still waiting on: Seller MUST deliver WITHIN 2]
```

That state is not terminal.
It has the seller's act and the tick past the seller's deadline as moves, and each is run on the evaluator like any other: the act leaves the same breach with nothing waiting (terminal), and the tick leaves `BY Buyer BY Seller`.
The remaining time is counted from the state's own clock (day 3, so 2 days left), and the deadline keeps its place among the other deadlines in the state's key, like any live one.
Two breached states that blame the same party are two states when one has a part waiting and the other has not.
On the fixture the graph grows from 11 states and 24 transitions to 12 and 26 (measured 2026-11-23); `resell.l4`, the contract of smucclaw/l4-ide#1087 (the seller SHANT resell), from 4 and 6 to 8 and 15.

**What it cannot read.**
The explorer carries the obligations the contract held before the breach.
A part that was armed only after the breach, by the continuation of one that was then taken, was never held: the answer the explorer reads keeps a breach's blame and nothing of the other side.
The same note also names a part of the contract that the evaluator is waiting on and that the explorer cannot match to anything it held before: on `jl4/examples/ok/every/run-lest.l4` it names the members of an `EVERY` (measured 2026-11-23), where the cause is not a continuation, and the sentence says "usually" for that reason.
`jl4/tests-cli/fixtures/explore-breached/continuation.l4` is the seller's delivery with an invoice due 3 days after it.
After the buyer's breach and the delivery, the evaluator is waiting on the invoice, and a later tick adds the seller's blame (`l4 run` on `(WAITUNTIL 3)`, the delivery at 4, `(WAITUNTIL 8)` gives `BY Buyer BY Seller`).
The explorer names that state and says so, and exits 2:

```text
UNTRIED 1: (unread) Seller MUST (at continuation.l4:19:32-44) (it is still running and is not one the explorer held before it: usually armed after the breach, by the continuation of a part that was then taken, or on a side of an ROR that was lost or dropped, or left running by an earlier call whose answer is the contract explored here, so what it asks and when cannot be read back)
```

The state is listed, is not marked terminal, and has no moves, because none can be built for it.
So for a contract whose seller's side has a continuation, the graph is not complete after a breach on the other side, and the line says it is not.
Completing it needs the explorer to read the other side's residual, which the evaluator keeps for a later call ([A run in more than one call](consequences.md#a-run-in-more-than-one-call)) and the answer the explorer reads leaves out.
Of the 78 files measured, 7 name such a norm, and all 7 already exited 2 for another reason; no file changed its exit status for this (2026-11-23).

A contract that is itself what an earlier `EVALTRACE` returned is explored the same way.
When that call ended in a breach, or in an open `ROR` with one side lost, duties can be running that its answer does not show, and no position before it holds them.
The explorer names them as untried and exits 2, and a property is then reported as unknown and not as holding (`jl4/tests-cli/fixtures/explore-breached/earlier-call.l4`).
The same goes for a contract that begins with a `BREACH` beside a duty.
Explore the contract from its own start, with the earlier events given to [`--from-trace`](#starting-from-a-history---from-trace), to have those duties tried.

## Starting from a history: `--from-trace`

A `#TRACE` records what has happened so far: the seller delivered on day 2.
With `--from-trace`, `l4 explore` replays each trace's events first, as `l4 run` replays them, and explores what can happen after them.
The events are replayed in the order `l4 run` takes them, which is time order for a trace that starts at a number ([The order events are taken in](EVENT.md#the-order-events-are-taken-in)), except in the two cases [A trace that starts at a number says where its clock stands](dated-traces.md#a-trace-that-starts-at-a-number-says-where-its-clock-stands) names.
Each event is numbered by where it is written.
A trace that starts at a date, with its events not written in date order, is refused in the words `l4 run` and `l4 lts` refuse it in.
The graph is then the map of the contract from where it stands now, not from its outset.

```bash
l4 explore lts-list-example.l4 --from-trace
```

```
saleContract, explored from the position at 0, after the 1 event of the #TRACE on line 27: 4 states, 6 transitions

s0  depth 0, residual r0
    after the history
    ledgers: nothing kept
...
Transitions (6):
  s0 -> s1  PARTY Buyer DOES payment OF 100
  s0 -> s2  time passes the deadline 9 (WAITUNTIL 10)
  s1 -> s1  terminal
  s2 -> s1  PARTY Buyer DOES payment OF 120
  s2 -> s3  time passes the deadline 23 (WAITUNTIL 24)
  s3 -> s3  terminal
...
Coverage: 4 states, 6 transitions; frontier exhausted; as at 2, after the history; no history event passed over; nothing refused; ...
```

From the outset the same file gives 6 states and 9 transitions, because the seller has not delivered yet.
After the delivery, state `s0` is the buyer owing 100 by day 9, and everything the seller could have done is behind it.
The coverage line says where the history left the clock: `as at 2`.

**One exploration per `#TRACE`.**
Without the flag, two traces of one contract that start on the same day are one exploration, since their events are not replayed.
With it, each trace is its own exploration, because each leaves the contract somewhere different.
`--from-trace` cannot be given with `--contract`, which names a rule with no events, and the run exits 1 if both are.

**Part of a history: `--events N`.**
Only the first N events of each trace are replayed.
`--events 0` is the outset, and gives the graph the run without the flag gives.
A trace with fewer than N events is refused, naming its line, and the run exits 1.

**Time passing: `--now T`.**
After the events, time passes to T, as `(WAITUNTIL T)` at the end of the trace would make it.
A T earlier than the history's last instant is refused (exit 1), since time does not run backwards.
A deadline passes only at an instant after it: an obligation due by day 9 is still owed on day 9 and is in breach on day 10.
So `--now 9` does not show the buyer's lapse, and the coverage line says so:

```
Coverage: 4 states, 6 transitions; frontier exhausted; as at 9, after the history; deadlines at or before 9 not yet passed, because a deadline passes only at a later instant (--now past it): Buyer MUST payment (EXACTLY 100) (deadline 9); ...
```

`--now 10` shows it: the buyer now owes 120, the graph has 3 states and 4 transitions, and no deadline is listed.
The same holds for a history whose last event falls on a deadline, and for a `SHANT` or a `MAY`, whose deadline at that instant has not yet ended the prohibition or the permission.
`--now` can be below 0, for a trace that starts before 0 (`AT -5`).

**Events written out.**
Each history event must be written as `PARTY p DOES a AT t` or `WAITUNTIL t`, where the explorer can read when it happened.
An event written as an expression, such as an `IF`, a `WHERE` or a rule that names an event, is refused, naming the event, and the run exits 1, even though `l4 run` replays it.

**An event no obligation took.**
An act in the history that no obligation takes changes nothing but the clock: a payment of 50 where exactly 100 is owed, an act by another party while one party's obligation is pending, or an act before its window opens.
The coverage line names each one with its place in the history, for example ``HISTORY EVENTS PASSED OVER 1: event 2, `PARTY Buyer DOES payment OF 50 AT 4` (no obligation took it)`` (`jl4/tests-cli/fixtures/explore-from-trace/sale.l4`).
An act whose only effect was to move the clock past a deadline is named too, and says so, and so is an act after the contract has already been fulfilled or breached with nothing still owed.
A `WAITUNTIL` is never named: moving the clock is all it is for.
An act that a later event hands on is not named either: an act past the deadline of an `EVERY … ONCE ALL HAVE WITHIN` barrier, which nothing takes when it arrives, is handed to the barrier's `LEST` when a later member's event arms it, and the act is then taken, late (`jl4/tests-cli/fixtures/history-note/handoff.l4`: the landlord's refund at 11 fulfils the first trace, and the second, with a `WAITUNTIL 11` in its place, is in breach).
An event that is named for no obligation having taken it is checked against the whole history: it was taken if the history has the same matches without it, which is how a hand-off is seen and what a replay that ends at the event cannot see.
Of two identical acts at one instant, one of which an obligation took, the later is the one named, and a wrong-valued act at the instant of the right one is named whichever is listed first.
The coverage line and `l4 run`'s note read it from one function (legalese/l4-ide#1206).
This does not change the exit status.

`l4 run` says some of this under the result of a `#TRACE`, in the words of that line (a dated trace's events are printed there as day numbers and here as dates) and from the same replay, in its `Notes:` and in the `notes` of `l4 run --json` ([history-note-example.l4](history-note-example.l4), where the Host's act is passed over by the Guest's ban):

```
Result:
  FULFILLED

Notes:
  HISTORY EVENTS PASSED OVER 1: event 1, `PARTY Host DOES smoke AT 10` (no obligation took it). It was looked at by 1 obligation for another party. This note changes neither the result nor the exit status; `l4 explore FILE --from-trace` lists these and any others.
```

It is there for the author who expected a breach, so it appears only where the result is `FULFILLED`, and only for an act that no obligation took and that did nothing else.
It does not name an act whose only effect was to move the clock past a deadline (how a breach is tested).
If another obligation turned the act away (it was for another party, wanted another act, or had a guard that was false), the act is named, and the note says that it also moved the clock past a deadline.
It does not name an act before its window opens (which has a note of its own, [AFTER](AFTER.md)), nor an act after the contract was already fulfilled or in breach.
Where the result is a breach, there is no note: the result already says that something went wrong.
Nothing silences the note for one `#TRACE`: to remove it, drop the event from the trace, or change the trace so that an obligation takes it.
A replay that fails, goes over `--eval-timeout` or `--max-eval-memory-mb`, or takes more than a minute gives its own `#TRACE` no note, and changes the note of no other.
It is in `l4 run` and `l4 run --json` only, not in `l4 batch`, the editor or the decision service.

**What is printed.**
Each state's `first reached by` is the explorer's own moves after the history, and `--max-depth` counts only those.
A counterexample or witness of a property is printed as the whole trace, the history first, then a comment, then the explorer's moves, so that pasted into the file it runs under `l4 run` as it stands:

```
#TRACE `the arrangement` AT 64800 WITH
    PARTY World DOES `Alice checks whether dinner is bought` AT 65100
    -- l4 explore's own moves from here
    PARTY World DOES `ledger records Bob's purchase` AT 65100
    PARTY World DOES `Alice buys dinner` AT 65100
```

That is the dinner example's first trace after its first event, checked against `every dinner was accepted while open` (`jl4/examples/explore/brief/d1-naive.l4 --from-trace --events 1`, with the brief's safety flags; `violated after the history and 2 events`, exit 4).
The history's instants are written as numbers, as the explorer writes its own; a dated trace's are written back as dates where every instant is a whole day.
On a dated trace the explorer counts in day numbers, as `DATE_SERIAL` does: `--now` takes a day number (`DATE_SERIAL (YMD 2026 6 20)` is 740151), the coverage line's `as at` is one, and so are the instants of the `from` events in the JSON, which replay from the start's day number.
The explorer runs a dated trace on day numbers, so a contract that counts a calendar period (`WITHIN 1 months`) cannot be run that way: from the outset the act is untried (exit 2), and after a history in which the period is counted the contract cannot be run at all, so the run says so and exits 1 (`jl4/examples/ok/period-deadline-dated.l4`, measured 2026-12-09).
With `--json`, each graph gains a `from` object: the history's `events`, the `traceLine`, `eventsOfTrace` and `traceEvents`, `now`, `asAt`, `passedOver` and `deadlinesNotPassed`.
The `from` events followed by a state's `path` are what replays to that state.

A history that ends in a breach with a part still waiting keeps that part ([A breach with a part still waiting](#a-breach-with-a-part-still-waiting), above): on `jl4/tests-cli/fixtures/explore-from-trace/carry.l4`, after `WAITUNTIL 3` the buyer is in breach and the graph still explores the seller's deadline passing at 5.

The three flag names, the naming of an event no obligation took and the refusals above were decided by Claude 2026-12-09, pending Meng's review.

## What the explorer tries

**Acts.**
Each obligation, permission or prohibition in force offers its own act, done by the party it names, and for each distinct deadline there is one move to just past it, which this page calls a _tick_.
These are the same candidates `l4 lts` tries, and [that page](lts-list.md#the-sections-and-when-each-appears) says which.
An event that no obligation in force offers is never tried: the graph is the graph of what the contract's own rules allow.
There is one move that no obligation offers and that `l4 lts` does not list: the tick that settles a breach that may still grow ([below](#a-breached-state-says-which-failure-decides-it)).

**Acts the rule leaves open.**
When a rule leaves part of the act open, as in `MAY act` or `MUST payment amount`, `l4 lts` runs one example act and says so ([Acts the rule leaves open](lts-list.md#acts-the-rule-leaves-open)).
`l4 explore` cannot stop at one: it has to try them all.
It does so when the open part has a finite set of values, which means a `BOOLEAN`, a `DECLARE … IS ONE OF`, or a record whose fields are all finite in the same sense.
It **refuses** when the open part is a `NUMBER`, a `STRING`, a `LIST`, or a type with type arguments (a `MAYBE`), or any other type whose values cannot be listed (a recursive type, say), or when the acts it would have to list number more than `--max-acts` (4096).
A refusal names the variable the rule leaves open, its type, and the field that cannot be listed, and the finite constructors beside it are still explored.
It never tries a sample in the place of a refused act: `0` for every number would be a claim about numbers it never tried.

**When.**
By default an act is tried at whole instants, because contract time is discrete: a day, an hour, whatever unit the contract's numbers are in.
The one other instant is the clock where the position already stands.
It is a fraction after a start such as `AT 0.5`, and after time passes a deadline that is itself a fraction: when `WITHIN 2.5` lapses the explorer lets time pass to 3.5, and an act that follows is tried at 3.5 (measured 2026-11-24 on `jl4/tests-cli/fixtures/explore-instants/frac-wait.l4`, which shows `PARTY Q DOES b AT 3.5`).
`--grid` is the way to try the instants between whole ones (below).
Which whole instants is the question the page "[Where the region scheme stops being exact](#silent-not-on-the-coverage-line-either)" answers the other way round, so here is what is tried and why.
After an act at some instant, the deadlines the contract is then waiting for are of two kinds.
Some were already running, or are fixed to an instant that was already fixed (`WITHIN 3 OF THE DEADLINE`): they do not move with the act.
Others are started by the act itself (`HENCE … WITHIN 5`): they fall five units after it.
Which comes first, and above all whether two fall on the same instant, depends on when the act was done, and a breach on a day when two deadlines fall together names both parties.
So the explorer tries an act at:

- the instant of the last event;
- the earliest live deadline itself, and never past it, because the contract would expire the deadline first and the arrow would carry the act's name for the deadline's effect (a later instant is reached by the tick past the deadline, then the act);
- the instant its own window opens, when it has one that has not opened yet (`AFTER`), and the instants other live windows open, since an act is taken or not according to which side of an opening it falls on;
- each **tie**: the instant at which a deadline the act starts would fall on one already fixed, and the instant at which one already fixed, that only the position the act leads to holds (`WITHIN 3 OF THE ARMING`), is reached;
- one whole instant between each two of those, when there is one;
- and, when the position holds no deadline at all and there is no `--until`, one whole instant past the last of them.

The last of these is for a deadline that only the next position holds, when this one holds none.
Take `PARTY Post DO deliver`, which has no `WITHIN`, followed by `HENCE PARTY Body MUST answer WITHIN 30 OF 0 LEST BREACH BY Body`.
The Body's deadline is fixed at day 30 whenever the letter is delivered, so delivery on day 31 leaves the Body no move that avoids the breach, and no tick leads there, because before delivery nothing has a deadline.
The explorer therefore tries the delivery `AT 31` as well, and gets 5 states; on an `unstable` build of 2026-12-17, without this instant, it got 4 ([legalese/l4-ide#1085](https://github.com/legalese/l4-ide/issues/1085)).
A position that holds a deadline gets no such instant, whether the deadline is still ahead, has passed, or cannot be read.
What lies further on is left to the tick, and that does not reach everything: the coverage line names what it can of the rest, as "positions that differ only in the clock" ([below](#loud-the-exit-status-is-not-0-and-the-line-says-why)).

The ties are found by running the contract, as everything else here is: the act is tried at the instants the position names, and the deadlines of the positions it leads to say, for each obligation, which moved with the act and which did not.
It is never tried past `--until`.

**A tie that needs a chain of acts is named and not searched, unless you ask.**
An act is never tried past the earliest live deadline, and the deadline the first act starts is one of those, so where the first act falls decides whether a second act's tie can be reached at all.
The first act's boundary is then the fixed instant minus both offsets, and a longer chain adds more.
By default the explorer searches the ties of one act's own offsets only, and the coverage line says what it did not search: `UNTRIED 1: ties through chains of acts, for <acts> …`, with the instants that could put a tie in reach, and the exit status is 2.
The note also says what `--chains` does not reach and that `--grid 1` tries every whole instant up to a deadline or `--until`; the cases are listed under "Where the region scheme stops being exact" below.
It says so only for an act that a later act's offset could reach, so a contract with no chain says nothing about chains.
`--chains` searches them as well: the explorer runs again with what the acts that can follow each one were found to do, up to three times, until that stops growing.
It costs a larger graph, so it is not the default.
Measured on the 78 files in this repository's examples and docs that carry a `#TRACE` (2026-11-23, against `unstable` before the instants and the breached-position changes, with both in):

- by default, 3 files exit 2 where they exited 0 before.
  `jl4/examples/ok/every/run-in.l4` and `run-modals.l4` name a chain, and `--chains` finds what they left out (1068 states become 3138, and 68 become 203, in the larger graphs of each file), and `run-in.l4` still exits 2 under it, for the norms behind a breach that [the section above](#a-breach-with-a-part-still-waiting) names.
  `doc/reference/regulative/must-example.l4` names a chain that adds nothing: `--chains` explores the same 8 states and exits 0, because the line says what _could_ put a tie in reach and does not know that it does.
  `jl4/examples/explore/ledger/d3-reopen.l4` takes about five minutes before and after, at the 300 second limit the sweep ran under (it ended at that limit before and at the state bound in one run after), so its exit status is not a comparison;
- of the 405 graphs those files explore (leaving out the one that timed out), 342 have the same number of states as before, 58 have more and 5 have fewer.
  The five that have fewer are in three files (`breach-clocks.l4`, `deontic-breach-semantics.l4` and `every/run-lest.l4`), and none of the three changed its exit status;
  The largest growth is a block of `run-after.l4`, `EVERY Tenant t IN tenants MUST Sign t AFTER 3 WITHIN 30`, from 1 state to 11: the old explorer passed both acts over at every instant it tried and stopped at the outset, and the new one tries them at the instant the window opens;
- `--chains` costs states, and some time: the wall-clock figures this machine gave were too noisy to quote (the whole set took 505 and 593 seconds on two runs by default and 720 and 1169 on two under `--chains`, four files at a time, under a load that changed between them; `run-in.l4` under `--chains` took 254 seconds on one and ran past the sweep's 300 second limit on the other), so read the states and not the seconds.
  `run-modals.l4` still exits 2 under it, because the offsets kept growing after three passes, and the line says so.
  With no live deadline and no `--until`, nothing limits how late an act can be, so the explorer takes the first instant the act's window is open and the one after it, the ties, and, when the position holds no deadline at all, one instant past the last of them.
  The boundaries matter: a rule that treats an act at exactly the deadline differently from one just before it is only visible if the explorer tries the deadline itself, and a breach that names two parties is only visible if it tries the instant at which the deadlines meet.
  The coverage line says which scheme was used (`time by regions`) and how many acts were tried at how many instants (`instants: …`).
  By default a fraction is not an instant it chooses: a deadline or window opening that is not a whole number leaves the instants it needs untried, and the line says so.
  The clock where the position already stands is tried even when it is a fraction (a start of `AT 0.5`, or the instant after a deadline that is one), and `--grid` with a step that is not a whole number, such as `--grid 0.5`, tries the fractions that are multiples of it.

**What the cap and the window mean for a long deadline.**
Take `room.l4` with its numbers changed to deadlines of 365, 400 and 400 days (R, `a` and `u`) and acts that start deadlines of 30 and 14 days (Q and V), measured 2026-11-23.
Under regions it has 541 states and exits 2, in about 6 seconds; with `--chains` it has 861 states and exits 2, in about 15 seconds (measured 2026-12-22; they were 503 and 818, measured 2026-11-23 and again 2026-12-22, until a state kept which failure decides its breach; the exit is 2 under both because of the norms behind a breach, and under regions also because of the chain).
`--grid 1` on the same contract tries every day of every window, so each act in each state needs more than the cap of 256 instants, the clock tells states apart, and the run was stopped by the state bound (10000 states, 423,356 more not added) after 18 minutes, with the instant cap named for three acts (measured before the breached-position change and not run again: it is the one measurement here that takes that long).
A long deadline is therefore cheap under regions and expensive under a grid: `--grid` is for a contract that is short, or for the one rule that reads the clock arithmetically.

**What the regions graph is.**
It is an abstraction of contract time, and it says what it skipped.
Two positions with the same order of deadlines and different gaps between them have different futures, so the order alone is not enough, and the only exact abstraction is the graph of every whole instant: `--grid 1`, below.
Regions is the cheaper graph that tries to find every position the evaluator can reach, and where it knows it may not have (a chain tie, a fraction, the instant cap, a norm waiting behind a breach, positions merged across clocks) the line says "UNTRIED" and never "nothing untried".
What `nothing untried` promises is narrower than that: every move the contract offers in a state was tried at every instant the scheme chose, and whatever was not tried is named.
It does not promise that the graph holds every position the evaluator can reach: the scheme tries a sample of the instants and its state does not hold the clock, and the cases it is known to miss without saying so are listed under "Where the region scheme stops being exact".
`--grid 1 --until N` is the graph of every whole instant up to a deadline or `N`, for a contract small enough.

`--grid N` is the alternative, for a rule whose guard reads the clock arithmetically: it tries every multiple of N from the first instant the act's window is open up to the next deadline, and keeps the clock in the state, with the instant each live deadline falls at and each window opening opens at: two histories that reach one clock and entered a duty at different instants are two states when a later deadline is written `WITHIN 5 OF THE ARMING`, because that deadline falls on different days in them (legalese/l4-ide#1489).
The same holds while the duty that arms the later deadline is still waiting, even beside another duty: the state keeps the instant that duty was armed at.
It does so for a duty whose `HENCE` or `LEST` writes `THE ARMING` itself (not inside the `HENCE` or `LEST` of a duty written within it, where `THE ARMING` is that duty's own), names a rule that does, or hands on a value that does: one passed in as an argument, one already worked out to a contract, a record, a list or a function that holds it, or the continuation of a barrier (`ONCE ALL HAVE`), which the barrier holds and not its members.
A guard can read such an instant and leave it in no deadline, as `PROVIDED (THE JOIN MINUS THE ARMING) AT MOST 3` does, so the state also keeps the instant that `THE ARMING`, `THE JOIN` or `THE DEADLINE` stands for where the guard of a live duty reads it, itself or through a `WHERE` name or an argument.
The test is written on the text, and answers yes where it cannot tell, which costs states.
It answers yes for every member of a barrier as soon as the module, or a file it imports, writes `THE ARMING` anywhere, whether or not the barrier's own continuation does, because the member holds a placeholder and not the barrier's text: on a two-tenant barrier whose `HENCE` is a plain deadline, with an unrelated rule that writes `THE ARMING`, `--grid 1 --until 10` draws 194 states where it draws 92 if no rule writes it (measured 2026-12-29).
A barrier written in a duty's `HENCE`, whose join deadline is `WITHIN n OF THE ARMING`, makes the duty above it keep its instant too, though on a join line `THE ARMING` is the barrier's own: `--grid 1 --until 9` on such a contract draws 237 states where the key before this change drew 223 (measured 2026-12-29).
A duty that has a `WHERE` name and reads `THE ARMING` costs states too, because the state keeps the instant that stood where the name was defined as well as the one the duty counts from: on one such contract the states went from 110 to 342 to 702 as its window went from 8 to 16 to 24 days, where the key without that instant drew 38, 70 and 102 (measured 2026-12-29).
A contract that writes none of `THE ARMING`, `THE JOIN` and `THE DEADLINE` as a value, and `THE ARMING` nowhere, keeps none of these instants.
Two reviews tried a rule named by the `HENCE`, a continuation passed in as an argument, a rule written in a `WHERE`, a rule imported from another file, a `LEST`, an `AFTER … OF THE ARMING`, an `UPON EACH` fork, and one continuation handed to two branches as an `EVERY`, a record field, a list, a function or a rule that reads the ledger (2026-12-29), and the key holds the instant for each; a trace with dates was not tried.
That faults of this kind are mended one at a time and the key is not redesigned was ruled by Meng on 2026-12-29.
It explores the model in which every event happens at a multiple of N, so an act at any other instant is outside it, and the explorer cannot say what it did not try: `--grid 2` on a contract whose numbers are all even does not hold the position an act at 1 reaches (a review found one, 2026-11-23); use `--grid 1` to hold every whole instant.
N must be above 0: `--grid 0` is refused with `N must be a positive number` and exit 1, and a negative one is refused as not a number (measured 2026-11-24).
The step need not be a whole number: `--grid 0.5` on `half.l4`, whose deadline is 2.5, tried acts at 0, 0.5, 1, 1.5, 2 and 2.5 and exited 0 (measured 2026-11-24).
What it does check is the other half of the condition: a clock, a deadline or a window opening that is not a multiple of N, in a position it reaches, is named as untried, and so is a run with no deadline and no `--until`, because a grid has no end to try up to then.
The cost is the whole window: `--grid 1` on an obligation that is `WITHIN 365` tries 366 instants per act in each state, and the clock tells states apart, so the graph is several times larger than the regions graph for the same contract.
**One act is tried at no more than 256 instants in one state**, so that run exits 2 and says how many it did not try; `--max-instants 400` lifts the bound.
(On the dinner example below, `--grid 50` gives 20 states against 8; measured 2026-10-26, before the grid tried every multiple.)

**How far.**
Exploration is breadth first and every move is a full re-run of the contract, so a large contract takes time in proportion to its states.
`--until T` bounds the clock: no event later than T, and a tick past T is not taken.
`--max-depth N` (default 100) stops expanding states reached by more than N events, and `--max-states N` (default 10000) stops adding states.
The edge by which a breach becomes final is a step too, so a low `--max-depth` set by hand can be reached sooner because of it.

### A deadline written as a name

A `WITHIN` written as a name or as arithmetic is worked out by the evaluator, as a run of the contract would work it out, whenever it is _closed_: when it reads nothing that only a run decides, which is no input of the rule, no name local to it, no value an event carried, no anchor word such as `THE JOIN`, no ledger, no section's `GIVEN` that something may supply (a `WITH` names it in the file or in a file it imports, or nothing supplies it, or it is reached through a rule), no clock (`TODAY`, `NOW`, `CURRENTTIME`, `RULES EFFECTIVE DATE`) and nothing outside the file (`ENV`, `FETCH`, `POST`), either itself or through a rule it names, of the file or of a file it imports.
Numbers are closed, and so are rules of the file or its imports applied to numbers, when the rules read none of these.
A statutory period written once and named is the usual case:

```
DECLARE Person IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF refund

`the refund period` MEANS 14

GIVETH A DEONTIC Person Action
`the refund duty` MEANS
  PARTY Seller MUST refund WITHIN `the refund period`
  HENCE FULFILLED
  LEST BREACH BY Seller BECAUSE "refund late"
```

`l4 explore --contract "the refund duty"` explores it as it explores `WITHIN 14`: 3 states and 4 transitions, among them `time passes the deadline 14 (WAITUNTIL 15)`, and exit 0 (measured 2026-11-25).
The same holds for `WITHIN 5 PLUS 5`, for a name for `5 PLUS 5`, for a constant an imported file defines, for an `OF` anchor that is a name, for a deadline beside a literal `AFTER`, and for one armed by a `HENCE` or carried past a breach: each explores to the graph of its literal twin (`jl4/tests-cli/fixtures/explore-deadlines/`).
Before smucclaw/l4-ide#1107 the explorer worked out a `WITHIN` only when it was a literal number (it already worked out a closed `OF` anchor with no `AFTER` beside it), so this contract explored to 2 states, its breach was never reached, and the line said `UNTRIED 1: time runs out on refund (the WITHIN was never evaluated and is not a literal, so its deadline is not known here)`.

What is still not worked out is listed as untried (exit 2), and the reason in brackets says which it is:

- a `WITHIN` that reads an input of the rule (`GIVEN period … WITHIN period`) or a name a `WHERE` or `LET` defines, and the reason says which: ``the WITHIN reads `period`, an input of the rule, which the contract has not worked out yet, so its deadline is not known here``, or ``… reads `period`, a name the rule defines with WHERE or LET, …`` (a name bound any other way, such as a `CONSIDER` pattern's, is called a name local to the rule).
  A `WITHIN` that reads a value an event carried (`PARTY Alice MUST Pay n … HENCE PARTY Bob MUST ship WITHIN n`) gets a reason of its own, ``… reads `n`, a value an event carried, …``, but only from [`l4 lts`](lts-list.md), which lists the position after an authored `PARTY Alice DOES Pay 4`: the explorer refuses the act `Pay n` itself (``REFUSED 1: `n` of type NUMBER, constructor `Pay` (a NUMBER has no finite set of values)``), so it never reaches the deadline (`jl4/tests-cli/fixtures/explore-deadlines/locals.l4`, measured 2026-11-25);
- one that reads a ledger with `RECALL`, written in the `WITHIN` itself (`the WITHIN reads a ledger with RECALL, so it is worked out only in a run and its deadline is not known here`) or in a rule it names, of the file or of a file it imports, directly or through another rule (``the WITHIN reads `recorded period`, which reads a ledger, …``), because outside a run the ledger is empty.
  An `OF` anchor that reads a ledger is not worked out either (`the anchor of the WITHIN reads a ledger with RECALL, …`), and that is a change: on `unstable` the explorer works out ``WITHIN 2 OF fromMaybe 3 (RECALL `start`)`` against the empty ledger, explores to the deadline 5 and exits 0; it is now untried, and the exit status is 2 (`jl4/tests-cli/fixtures/explore-deadlines/ledger.l4`, measured 2026-11-25 on a build of `unstable` and on this change);
- one that reads the clock or the world outside the file, itself or through a rule of the file or of a file it imports, the standard library's `` `Today serial` `` among them: ``the WITHIN reads `clocky`, which reads the clock (TODAY), so it is worked out only in a run and its deadline is not known here``, or `the WITHIN reads the world outside the file (ENV), …`, because a run on another day, or in another environment, gets another answer: worked out outside a run, `` `clocky` MEANS ((DATE_SERIAL TODAY) MODULO 7) PLUS 3 `` is 8 under one `--fixed-now` and 5 under another (`jl4/tests-cli/fixtures/explore-deadlines/clock.l4`, measured 2026-11-25 as an `#EVAL`);
- one whose working out fails, such as a name for `10 DIVIDED BY 0`: `working out the WITHIN failed (Division by zero in the operation: DIVIDED BY), so its deadline is not known here`, and the exploration carries on;
- one that reads a section's `GIVEN` that something may supply, itself or through a rule of the file or of a file it imports: ``the WITHIN reads `the period`, a section GIVEN, which a WITH can supply, so it is worked out only in a run and its deadline is not known here``, or ``the WITHIN reads `the window`, which reads `rate`, a section GIVEN, …``.
  Something may supply it where a `WITH` names it anywhere in the file or in any file it imports, in a rule the deadline does not reach too (a `WITH` for a spelling that two sections declare keeps both open: decided by Claude 2026-11-30, pending Meng's review), and where nothing supplies it; a deadline that reaches the `GIVEN` through a rule is not worked out whatever supplies it, which is a known limit of this build, loud (exit 2), and not part of the ruling, whose fifth condition names acts only (kept as it was, decided by Claude 2026-11-30, pending Meng's review): the rule, called as the contract holds it, cannot be evaluated outside the run.
  Worked out outside a run, a `WITH` that supplies the `GIVEN` is not seen: under `` `the duty` WITH `the period` IS 10 PLUS 10 `` the run's deadline is 20, so the deadline is left untried and is not worked out at another value.
  Where no `WITH` in the file, or in any file it imports, names the `GIVEN`, nothing supplies it: a run cannot work the deadline out either, and the explorer leaves it untried with the reason (`jl4/tests-cli/fixtures/explore-deadlines/section-default.l4`).
  That is module-wide on purpose: the one `WITH` that names the `GIVEN` keeps every read of it untried, because a deadline it misses would be a silent wrong answer (exit 0), and an untried one is loud (exit 2).
  `/position` and the ledger's ticks are not given this reading: they work out no named deadline at all ([the ledger](ledger.md)).
  A `GIVEN` that a file it imports declares is named with that file, `a section GIVEN of readers.l4, which a WITH can supply only inside that file`, because the importing file cannot supply it: a `WITH` for it there is refused with `check/not-a-function`.
  An `OF` anchor that reads a section's `GIVEN` that a `WITH` supplies is not worked out, and that is a change: on `unstable` the explorer works one out, and explores ``WITHIN 5 OF `the start` `` under ``WITH `the start` IS 10 PLUS 5`` to the deadline 35, exit 0, where the run's deadline is 20 (`anchored deal` in the same file; measured 2026-11-29 on unstable-20261126-1be4053).
  A `WITHIN` naming a rule that reads one has the reason above that names the rule (`jl4/tests-cli/fixtures/explore-deadlines/section-reader.l4`), and in a file where no `WITH` names the `GIVEN` that reason still says "which a `WITH` can supply", although nothing does: the untried comes from the rule, not from a supply.
  The cost, ruled by Meng 2026-11-29 (card S1, Explore Deadline Rulings): a deadline whose `GIVEN` nothing supplies, in a file in which a `WITH` elsewhere names it, is untried as well (`the plain deal` in `jl4/tests-cli/fixtures/explore-deadlines/section-given.l4`, measured 2026-11-29);
- an `AFTER` that reads one of the things above: neither the window's opening nor a deadline that counts from it is known, and the line names both.
  An `AFTER` that names a date or a closed name is worked out, and so is a `BEFORE` date, where the trace starts at a date or at the serial of one (legalese/l4-ide#1650).
  Until 2026-12-30 neither was, and an `AFTER` was left out without a word.

A deadline whose working out is stopped at a limit is not listed as untried: the explorer refuses the contract and exits 1 (`the evaluator stopped at a limit working out a deadline: I stopped evaluating: it took more than 20000 steps, …` under `--max-steps 20000`, measured 2026-11-25), because a graph without that deadline's tick would be missing positions.
The memory limit of `--max-memory-mb` is such a limit: `jl4/tests-cli/fixtures/explore-memory/closed.l4`, a `WITHIN` that never ends, is refused with `I stopped evaluating: it used more than 2048 MB of memory.` and exit status 1 (legalese/l4-ide#1433).

## The coverage line

Every run ends with one line that says how much of the contract the graph covers.
A graph without it is a picture without a scale.
Here it is for the sale, with each clause labelled:

| clause                                                                                                  | what it says                                                                                                                                                                                                                                                                       | when it is not the quiet form                                                                                                                                                                                                          |
| ------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `6 states, 9 transitions`                                                                               | the size of the graph                                                                                                                                                                                                                                                              |                                                                                                                                                                                                                                        |
| `frontier exhausted`                                                                                    | every state found was expanded, and no new one turned up                                                                                                                                                                                                                           | `frontier NOT exhausted: …` names the bound that stopped it, `--max-depth` or `--max-states`, and a count of the states it left; for `--max-states` the count is of refusals, so a state reached twice is counted twice. Exit status 3 |
| `nothing refused`                                                                                       | every act the rules leave open was listed                                                                                                                                                                                                                                          | `REFUSED n: …` names each variable, its type and the field. Exit status 2                                                                                                                                                              |
| `nothing untried`                                                                                       | every move offered could be run, at every instant the scheme chose                                                                                                                                                                                                                 | `UNTRIED n: …` names each move and why it could not be run, and each act at instants it could not try (a fraction, the instant cap, a grid's end). Exit status 2                                                                       |
| `0 acts passed over`                                                                                    | how many (state, act) pairs the contract declined at every instant tried. A declined act is no arrow                                                                                                                                                                               | a count only: it does not say which acts                                                                                                                                                                                               |
| `no write-only cell dropped`                                                                            | no ledger cell was thrown away from the state                                                                                                                                                                                                                                      | `write-only cells dropped: …` names the ledger cells that were written and never read. Positions that differ only in those cells are one state                                                                                         |
| `time by regions (…)`                                                                                   | which way of choosing instants was used (the section above), and, with `--until`, `clock bounded at T`; with a bound, `n ticks past the clock bound not taken` says how many moves the bound cut                                                                                   | `time on a grid of N (the clock is in the state)` with `--grid`                                                                                                                                                                        |
| `instants: n acts tried at m instants (k ties, g gaps)`                                                 | how many (state, act) pairs were tried, at how many instants in all, and why those: `k` of them because a deadline the act starts fell on one already live, `g` as the whole instant between two others. A grid prints no ties or gaps                                             | an account, not a verdict: what the scheme could not try is among the `UNTRIED` entries, which is why this clause comes last                                                                                                           |
| _(only when present)_ `compared by name only: …`                                                        | a value a residual holds is handed on or built up more than five links deep, or is a recorded part that is worked out later (legalese/l4-ide#1358), or a party written by its heap address (legalese/l4-ide#1375), so two positions that differ only in it are taken for one state | it names each such name; for a value a join reads, or a ledger value or answer, it says that instead, and `UNTRIED` has `positions that differ only in what a name stands for`. Exit status 2                                          |
| _(only when present)_ `n ledger values compared by printed form`, `answers compared by printed form: …` | a ledger value, or a rule's answer, has no literal form (a function, say), so the graph can only show how it prints                                                                                                                                                                | states that print the value alike are still told apart by what it holds                                                                                                                                                                |

Two cautions on reading it.
**"Frontier exhausted" does not mean complete.**
It says only that every state the explorer found was expanded.
A run with `REFUSED 1` or `UNTRIED 2` prints it too, beside the clause that says the graph is partial.
**"Complete" in `--json` does not mean faithful.**
The `complete` flag in the JSON is true when nothing was refused, nothing untried and the frontier was exhausted.
It is true with ticks cut by `--until`, and true when write-only cells merged states, as the next section shows.

## The exit status

The exit status is for scripts, so that a CI job cannot read a partial run as a green one.

| status | means                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| ------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0      | the frontier was exhausted with nothing refused and nothing untried, and every property named holds                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| 1      | the file does not type-check; an option names nothing (a property, a `--contract`, a `--fair`); a property input named for a cell nothing writes; an `--until` before the outset; a property, `--emit`, `--fair` or `--from-trace` asked of a file with nothing to explore; a contract cannot be run at its outset; working out a deadline was stopped at a limit; an emitted file could not be written; `--from-trace` with `--contract`, `--events` or `--now` without `--from-trace`, `--events` past a trace's events, `--now` before the history's last instant, an `--until` before the end of the history, or a history event written as an expression or whose instant cannot be read |
| 2      | an act was refused, or a move could not be tried, or an act could not be tried at an instant the scheme chose (including a tie through a chain of acts, below)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| 3      | nothing refused or untried, but `--max-depth` or `--max-states` stopped the exploration                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| 4      | a property is violated (its counterexample is printed, and is real whatever else the run did)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| 5      | the exploration was complete but a property's verdict is unknown (every liveness property)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |

When a run has more than one of these, the order of the table is not the order of precedence: 1 wins, then 4, then 2, then 3, then 5.
A tick past `--until` is the exploration you asked for, not a failure of it, and does not change the status.

## Checking properties

A property can be checked against every state of the graph.
**Example file:** [explore-example.l4](explore-example.l4).
Alice and Bob each mean to buy dinner tonight, and neither wants to buy it if the other already has.
Alice checks whether dinner is bought and, if her check found it unbought, buys.
If Bob's purchase is recorded between her check and her purchase, two dinners are bought.
That is a race condition, and the file is written wrong on purpose so that there is something to find.
Everything that can happen is an act of one party, `World`, in one permission that recurs, and each act names its actor.
Bob's purchase is an act in the contract, because otherwise no exploration could vary when it lands.

A property is an ordinary rule that gives a `BOOLEAN`.
It takes the ledger cells it reads as inputs, each input named for its cell.
An input that is a `LIST` is filled with the cell's whole history, as `RECALL ALL` would; an input that is a `MAYBE` is filled with the latest entry a `RECALL` does not skip, as `RECALL` would.
There is no property syntax, so the flag carries the property's class:

| flag                             | asks                                                                                                                                                              | verdicts                                                     |
| -------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------ |
| `--always P`                     | is `P` true in every reachable state (safety)?                                                                                                                    | holds; violated, with a counterexample                       |
| `--reachable P`                  | is `P` true in some reachable state?                                                                                                                              | holds, with a witness; violated                              |
| `--stays P`                      | does no move go from a state where `P` is true to one where it is false (once true, always true)?                                                                 | holds; violated, with the move                               |
| `--eventually P [--if-always Q]` | does `P` eventually hold (if `Q` always does)? Liveness needs a fairness assumption and a model checker, so the states are labelled and the answer is left to one | unknown, always: `unknown (liveness: run the emitted model)` |

A property input named for a cell that no `RECORD`, `COMMIT` or `ATTEST` in the file or its imports writes is refused, with exit status 1, naming the property and the cell.
The cell is empty in every state, which is also what a typo in the input's name gives, and nothing else tells the two apart.
`--unwritten CELL` lifts the refusal for that cell alone, and may be repeated.
Use it for a cell written by something the text cannot show, or empty by design in this file: one set of properties serves several designs.

The property of the example says that a dinner is bought only if the ledger said unbought at the instant the purchase took effect.

```bash
l4 explore explore-example.l4 --until 100 --always 'every dinner was accepted while open'
```

```text
`the arrangement`, explored from its outset at 0: 8 states, 7 transitions

Checks (1): 1 violated

always `every dinner was accepted while open`: violated after 3 events (state s6)
  reads `open at acceptance` (every entry, in OFFICIAL's ledger)

-- `every dinner was accepted while open` is FALSE after the 3 events below (l4 explore; replayed on the evaluator)
#TRACE `the arrangement` AT 0 WITH
    PARTY World DOES `Alice checks whether dinner is bought` AT 0
    PARTY World DOES `Bob buys dinner` AT 0
    PARTY World DOES `Alice buys dinner` AT 0

Coverage: 8 states, 7 transitions; frontier exhausted; nothing refused; nothing untried; 17 acts passed over; 8 ticks past the clock bound not taken; no write-only cell dropped; time by regions (whole instants: the last event, the deadline, window openings, the ties between a deadline an act starts and one already live, and one between each; the clock is not in the state), clock bounded at 100; instants: 24 acts tried at 72 instants (0 ties, 24 gaps)
```

The counterexample is a `#TRACE`, and it is real: before printing it the explorer replays it on the evaluator afresh and evaluates the property on the ledgers that replay leaves, and prints it only if the answer is the one the graph gave.
A path that does not replay is reported as `unknown` with the path marked `NOT reproduced on replay`, which means the explorer merged two positions the property tells apart.
Pasted at the end of `explore-example.l4`, the trace runs under `l4 run` and the official record ends ``COMMIT `open at acceptance` IS FALSE`` (checked 2026-10-26): Alice's purchase took effect after Bob's.
The file's own `#TRACE` is the same three steps at days 10, 11 and 12.

**The times in a printed counterexample are not times anyone chose.**
Every event carries the instant of the outset (`AT 0`), because the explorer tries an act first at the instant of the last event.
The order of the events is the finding.
The clock times are not, and a rule whose guard reads the clock would not reproduce at them.

With `--json` the object also carries `checks`, each verdict with its path, and `labels`, each property's value state by state.

## A breached state says which failure decides it

A contract can be in breach for several things at once: the seller missed delivery and the buyer missed payment.
Who is blamed then is not everyone who failed.
The rule L4 follows (Hvitved's contract language, CSL) is that the earliest breach decides, and that failures which happened together are all blamed.
In an `ROR`, which is lost only when both sides are, it is the latest failure that decides.
In a barrier (`EVERY … ONCE ALL HAVE`) it is the earliest, whichever member comes first on the roll.

A breached state in `--json` says which failures decide it, in three keys that carry the names `l4 batch` uses for a breach (`l4 run --json` prints a breach as text, so it has none of them):

- `failures` is every failure the breach names, in the order the breach lists them, which is the contract's and not the order they happened.
  Each has its `type` (`deadline_missed`, or `explicit_breach` for a `BREACH` the contract declares) and its `party` (`null` when the breach names nobody).
  A missed deadline also has the `action` it missed and its `deadline`, and a declared breach with a `BECAUSE` has its `reason`.
  A failure here carries less than `l4 batch`'s: no `effective` or `observed` instant, and the party is the text the contract prints, not a JSON value.
- `decisive` lists the positions in `failures`, counting from 0, of the failures that decide the breach.
  One position means that failure decides it alone.
  All of them means they happened together.
  `breach` lists the parties the failures name, and a failure that names nobody (a `BREACH BECAUSE "…"` with no `BY`) is left out of it, so `breach` and `failures` need not line up: read `decisive` as positions in `failures`, never in `breach`.
- `provisional` is there only when it is true.
  The breach stands: what may still change is which failures decide it.
  A part of the contract is still open, so another failure may turn out to have happened at that same instant and join the deciding ones.
  An event at a later instant settles it, or the open part coming to an end; another event at the same instant does not.
  The graph draws that: a state whose breach is provisional has an edge `the breach becomes final (WAITUNTIL n)` to the state where the clock has left that instant and the breach is final (`provisional` is gone) (legalese/l4-ide#1503, ruled 2026-12-29).
  `n` is one unit later, or the next point of a `--grid`, or half way to a deadline less than a unit away.
  The edge is not drawn where a deadline's tick goes to that same instant, because that tick settles the breach and says whose duty lapsed.
  A deadline that the explorer could not read has no tick, so this edge can pass it without saying so.
  Where the graph says a duty is `(unread)`, the state this edge leads to can therefore name fewer parties than a run does.
  On `(BREACH BY ann) RAND (PARTY ben MUST pay WITHIN 3)` the graph ends with a final breach that names ann alone, says that ben's duty is unread, and exits 2; `l4 run` with `WAITUNTIL 4` names ann and ben.
  The edge has none of the keys a tick past a deadline has, and under `--until` it is counted among the ticks past the clock bound that were not taken.
  A state can have two of these edges with different `n`, because histories with different clocks can reach one state.
  To replay the state's `first reached by` history with `l4 run`, use an `n` later than the last instant in it: with an `n` equal to it, the run still says `BREACHED, PROVISIONALLY`.

On the contract above (`sold2`, written seller first, with the buyer's deadline on day 2 and the seller's on day 5), the state that blames both says:

```json
{
  "breach": ["Seller", "Buyer"],
  "failures": [
    { "party": "Seller", "type": "explicit_breach" },
    { "party": "Buyer", "type": "explicit_breach" }
  ],
  "decisive": [1]
}
```

`decisive` is `[1]`: the buyer's, because the buyer's deadline (day 2) is earlier than the seller's (day 5).
Had both deadlines been day 5 it would be `[0, 1]`.
`sold2`'s deadlines are fixed when the contract starts, so it has one order.
Where which duty lapses first depends on when the acts that armed them were done, the three orders (alice's first, bob's first, both together) print the same breach and are three states, not one: `two clocks` in `jl4/examples/explore/breach-order/breach-order.l4`, which also has an `ROR`, a barrier and a breach that is still provisional.
The text output and `--dot` mark it too: a state whose breach names several parties but is decided by fewer has a line `breach decided by …` under its number in the text output, and `decided by …` in its label in `--dot`; a failure that names nobody is written `(nobody named)`; and a provisional state says `may still grow`.
A state where every failure decides, and nothing is open, says nothing.

Here is part of what `l4 explore` prints for `fidelity clause` in [the wedding vows](../../courses/foundation/wedding-vows-example.l4); the output is cut.

```
s1  depth 1, residual r1
    breach may still grow
    first reached by:
      PARTY Spouse1 DOES `be unfaithful` AT 0
    ledgers: nothing kept
s5  depth 2, residual r4
    first reached by:
      PARTY Spouse1 DOES `be unfaithful` AT 0
      WAITUNTIL OF 1
    ledgers: nothing kept

  s1 -> s3  PARTY Spouse2 DOES `be unfaithful`
  s1 -> s4  PARTY Spouse2 DOES `be unfaithful`
  s1 -> s5  the breach becomes final (WAITUNTIL 1)
  s5 -> s4  PARTY Spouse2 DOES `be unfaithful`

  r1  DEONTIC BREACHED, PROVISIONALLY:
        BREACH
        BY Spouse1
        BECAUSE "was unfaithful"
        [still waiting on: Spouse2 SHANT `be unfaithful`]
  r4  DEONTIC BREACHED:
        BREACH
        BY Spouse1
        BECAUSE "was unfaithful"
        [still waiting on: Spouse2 SHANT `be unfaithful`]
```

A state in breach that says `breach may still grow` is provisional.
A state in breach that does not say so is final.
In `s1`, Spouse1 has broken the vow and Spouse2 may yet break it on the same day; in `s5` that day is over.

A contract that is not in breach can hold failures too.
When one side of an `ROR` is lost, the evaluator takes it out of the contract it prints, and keeps who lost it, and the duties of that side that are still running, because what the `ROR`'s breach names depends on them.
In `jl4/examples/explore/breach-order/breach-order.l4`, `lost side` is `((PARTY carol MAY go … HENCE BREACH BY carol) RAND (PARTY dave MAY go … HENCE BREACH BY dave)) ROR (PARTY erin MAY go … HENCE BREACH BY erin)`: after dave's act and then erin's, at day 0, the breach names dave and erin; after carol's and then erin's, carol and erin.
The state after the first act is two states, one for each way the side was lost, and in `lost running` a duty of the lost side goes on: carol's act, erin's at day 0 and then time passing day 5 give a breach that names carol, dave and erin with their days; carol's act, time passing day 5 and then erin's act on day 6 give one that names erin alone.
Two kinds of duty on a lost side cannot be carried, and the state names them unread instead, so the run exits 2 and the coverage line says so: the members of an `EVERY` on the lost side (`lost fork`), and the duties of a position whose own obligations cannot all be matched to a step, such as one rule used twice for one party (`twins`).
A state then says `(unread)` for them in its `[still waiting on: …]` line, which is part of its residual in the text output and in `--json`, and the coverage line counts them as untried.
The party of such a norm is named as the source writes it (`(unread) Person OF "Cy", 3 (as written) MUST …`) where it has fields that nothing has evaluated, and a member of an `EVERY` by its place in the roll (`(unread) member 2 of 3 MUST …`), and not by the heap addresses of its fields (legalese/l4-ide#1358).
Two parties that the source writes alike, a rule input that holds different values on different paths, are one entry on the coverage line and can be one state, and the run exits 2 all the same.
This is done only where the step log holds a failure (a breach, a missed deadline that breaches, a barrier that fails or whose join deadline passes, as in `lost by join`) or an `ROR` that was decided on one side, and only at a site that has more steps waiting than the residual lists as live.
It is a heuristic, and it errs towards naming: a barrier beside such a part whose own `LEST` has fired has members that no longer run, and the state can name one of them all the same.
The cost is a run that exits 2 for a contract with nothing missing, never a wrong answer.
The same holds for the other side of an `ROR` that has been fulfilled, when a side reads an input that is not known and L4 runs the sides one after the other (`jl4/tests-cli/fixtures/sibling-reads/ror-in-rand-swapped.l4`): a plain duty there is a move, and the members of an `EVERY` and twin duties there are named unread (`sibling fork`).
`jl4-core/test/LtsExploreSpec.hs`, block 15, follows those histories through the graph and through the evaluator and requires the same names, and the reasons where a party can lose two sides for different reasons.

`jl4-core/test/LtsExploreSpec.hs`, block 14, checks this on the evaluator.
For every breached state of those contracts, and of the 29 corpus files where an order could have been lost (`corpus-files.txt` in the same directory, three of which import another file and are not read alone), it replays the path that first reached the state and requires the verdict to equal the state's.
For each of those contracts it also requires the graph under regions to have the same breach verdicts as a graph that tries every day (`--grid 1 --until 20`), where the clock tells states apart, and that the three orders of `two clocks` are three states.
It does not replay the other paths into a merged state one by one: an edge says where it goes, not which of its source's merged positions it was taken from, so the evaluator cannot be asked about each.

## What a party can bring about: `--by`

The graph shows every move. `--by NAME` asks a narrower question: what can this one party, NAME, make happen, whatever the others do?
A tenant wants to know whether they can be sure the repair is made, or only if the landlord lets them, or not at all.

```sh
l4 explore jl4/tests-cli/fixtures/explore-cure/lease.l4 --contract lease --by Lessee --goal 'the repair was made'
```

```text
By Lessee, goal: the repair was made:
  NEEDS COOPERATION: Lessee can reach it only if the others let it happen, in the model
  The acts taken as Lessee's: PARTY Lessee DOES repair
```

The answer is one of three fixed words, or `unknown`.

| answer            | means                                                                                                                      |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------- |
| UNILATERAL        | NAME can make sure of the goal, whatever the others do                                                                     |
| NEEDS COOPERATION | some course of events reaches the goal, but the others can stand in the way, so NAME needs them                            |
| OUT OF REACH      | no course of events reaches it, whoever moves                                                                              |
| unknown           | the graph leaves out something the answer depends on; the output says what, and `--chains` or a bigger bound may settle it |

"Whatever the others do" is read as a game.
At every position the others move first, by any acts they can do and as many as they like.
Then NAME acts, or lets the next deadline pass, one deadline at a time.
Then the others move again.
NAME is sure of the goal only if it can get there however the others play.
The others going round in circles for ever, switching a porch light on and off, do not stop NAME: NAME can act at any point on the circle.
Waiting is NAME's own choice, so a party can always let a deadline pass.
The tick that settles a breach (`the breach becomes final`) is no deadline's, so the game does not take it for a move of the clock, and a graph that draws it gives the same answer as one that does not.

### Choosing the goal

`--goal` says what NAME is after.

- **a boolean decision of the module**, such as `the repair was made`: NAME reaches a position where it is true, or there is a breach and the verdict on it does not name NAME.
  The verdict is the one the evaluator gives: the earliest failure decides, and a tie names all of those at that moment.
  A breach at the same moment as NAME's own is a loss.
- **`unblamed`**: NAME can make sure it is never named in a breach.
- **`fulfilled`**: NAME can make sure nobody ever is in breach.

With no `--goal`, `--by` means `unblamed`, and the first line of the output says it is the default and how to ask about another goal.

When the others can end the contract in a breach that is not NAME's, and NAME is still unblamed, the output says so:

```text
By Lessor, goal: unblamed, the default; use --goal to ask about another:
  UNILATERAL: Lessor can make sure of it, whatever the others do, in the model
  The win rests on another's breach in some of the others' plays: they can end this in a breach that is not Lessor's, and Lessor is unblamed all the same.
  The acts taken as Lessor's: PARTY Lessor DOES `pay fine`; PARTY Lessor DOES lock
```

The line is printed when NAME can make sure it is unblamed and cannot make sure nobody is ever in breach: whatever NAME does, some play of the others ends in a breach, and it is not NAME's.
It does not say that NAME's own route involves a breach: if the others do their part, nobody need be in breach at all.

NAME's acts are found as `--fair` finds an actor: a party, an act's constructor, or the first words of a constructor's name.
A name that is written in backticks in the file can be given with or without them.
Parties built by one constructor, `Person OF Ann` and `Person OF Bob`, are one party to `--by Person`; `--by 'Person OF Ann'` names Ann alone.
The output lists the acts it took, so a name that matches too much shows.
A name that matches no act of a graph that is complete, and that no breach names, is refused, exit 1.
A party with no act of its own, such as a guarantor who is only ever named in a breach, is not refused.
A graph that was cut short may have left out every act of a real party, so there the name is not refused and the answer is `unknown`.

### When the graph is not finished

The answer is about the graph, and a graph can leave things out: acts the explorer did not try at some instant, ticks past `--until`, a position cut at a bound, a norm it could not draw.
A reader takes the answer and skips a note, so an answer is given only where what was left out cannot change it.
UNILATERAL stands only if NAME's winning route never passes through a position with moves that were not drawn, and OUT OF REACH never stands over a position that can still be reached.
Otherwise the answer is `unknown`, and says what was left out:

```text
By Lessee, goal: the repair was made:
  unknown: Lessee is not settled on the graph drawn
  The acts taken as Lessee's: PARTY Lessee DOES repair
  Not settled: the graph has 16 state(s) with moves the explorer did not draw (ties through chains of acts, for PARTY Lessor DOES `switch off`, PARTY Lessor DOES `switch on`), and the answer turns on it.
```

That is the porch contract of `jl4/tests-cli/fixtures/explore-cure/porch.l4`, where the landlord switches a light on and off, with the run exiting 2 for the same untried ties.
With `--chains`, which tries those ties, the graph is complete and the answer is UNILATERAL.
A rent paid again and again for ever is `unknown` for `unblamed`, because nothing in the graph shows time passing.
The same holds, more cautiously than it needs to, where an act of NAME's can be repeated with no deadline passing in between and NAME also needs that act once on the way into a loop that does have a deadline in it: the answer is `unknown`, and the exit status 5.
A goal that is a decision of the module is `unknown` where the decision could not be worked out in some state (it divides by zero there, or reads a cell written to different ledgers in different states): those states are counted open and named.
A contract after its last deadline, where a breach names nobody, is `unknown` too:

```text
By Buyer, goal: unblamed, the default; use --goal to ask about another:
  unknown: Buyer is not settled on the graph drawn
  The graph has no act left in it, so none of Buyer's is.
  Not settled: the graph has a breach that names nobody, so no party is blamed for it, and the answer turns on it.
```

### What it does not say

- It reads the graph the explorer drew, at the instants it tried. `--grid` tries more.
- It treats everyone but NAME as one player who chooses against NAME. A contract whose other parties are known to cooperate is not modelled; that is what NEEDS COOPERATION says.
- It does not print the route that wins. It says when some plays of the others end in a breach that is not NAME's, and does not show which.
- With `--dot` the graph is the output, so the answer is written to standard error, as the coverage line is. With `--json` it is under `by`, with `openStates` (how many states the answer could not read) and `graphComplete`.

The exit status is the run's, as in the table above: 2 where something was left untried, 3 where a bound stopped the run.
Status 5 is also given where the answer at the outset is `unknown` and nothing else is wrong.
The rulings behind the answers, and the cases checked, are in [`specs/todo/EXPLORER-BY-SPEC.md`](../../../specs/todo/EXPLORER-BY-SPEC.md).

## Handing the graph to other tools

`--json` prints the graph as JSON, one object per contract explored: `contract`, `at`, `states` (each with `id`, `depth`, `path`, `residual`, `ledger`, `terminal`, `breached` and `breach`, and for a breached state `failures` and `decisive`, and `provisional` when it is true), `transitions` (`from`, `to`, `label`, and `kind`: `act`, `tick` or `terminal`, with the keys below for an act or a tick) and `coverage`.
The coverage object carries every clause of the line as a key, and `line` holds the line itself.
`--dot` prints GraphViz.
With either, the coverage line also goes to standard error, so that a run piped into another program still says where a person will see it how much it covered.

An act or a tick edge also says whose move it is, so that a script does not have to parse `label` for the party, the act, the modal or the deadline.
`label` is unchanged: it is the edge's name in the emitted models.
An act edge carries `party`, `act` and `modals`.
`act` is spelled as the label spells it, so the label is `PARTY <party> DOES <act>`.
`modals` lists `MUST`, `MAY`, `SHANT` or `DO` for the obligations the act matched, each modal once.
One act can match a `MUST` and a `SHANT` at once, so read the whole list.
An act before a window opens does not match that window's obligation, and an act that comes after the deadline of the obligation it names no longer matches that obligation (it can still match what the lapse leads to, such as a cure on the same act, so `modals` can be non-empty beside a `whose` that names the same act).
Such a late act lapses the duty, as a tick does, and its edge then carries `whose` too.
An act edge has no `known`: its `party` is spelled as its label spells it, which for a party the evaluator had not evaluated is the expression as written.
A tick edge carries `deadline` (the number its label prints), `first` and `whose`; the tick that settles a breach (`the breach becomes final`) carries none of them, because it is no deadline's.
`first` is true on the tick with the earliest deadline among those the explorer offered at the state, in the visit that took it.
`whose` lists every duty of a party that the evaluator lapsed at the tick, earliest deadline first.
It is read from the evaluator's own record of the event, so a tick lists the duties its stamp passes, not only those of the deadline it is named for, and a cure that a lapse arms and that itself lapses within the same tick is listed too.
Each entry carries `party`, `modal`, `action` (the action pattern as the evaluator prints it: an `EXACTLY` stands where the contract gave a value, and a variable that an `EVERY` binds stays a variable), `known` and `rank`.
`rank` is 0 for the earliest deadline among the duties lapsed at that event, 1 for the next distinct one, and so on, and duties with one deadline share a rank: it is the order of the lapses without an instant.
`party` is the party's name where the evaluator had forced it (`known` is then true), as `l4 lts --json` writes it, and otherwise the party with the fields it had not evaluated shown as `…`, or `null` with the party as the contract writes it under `partyAsWritten`.
A state carries `breached` and `breach`, the parties its breach names, in the order the breach lists them.
From the outset of `jl4/tests-cli/fixtures/explore-breached/sale.l4`, the tick named for the seller's day 5 also lapses the buyer's day 2, and `rank` says the buyer's came first (0) and the seller's second (1).
Four of these are choices, decided by Claude 2026-11-30, pending Meng's review: `whose` lists everything the evaluator lapsed (a first version listed only the duties of the deadline the tick is named for, and left the buyer's lapse out of the tick named for the seller's day 5), `rank`, `breached` (so that an empty `breach` is not read as "nobody is blamed"), and `whose` on an act that reveals a lapse.
None of this is an error; the cases below return an answer that reads more firmly than it is.

- **The order in `breach` is the contract's, not the order the duties lapsed; `decisive` says which of them decides.**
  Written seller first, the same two duties give `["Seller", "Buyer"]` although the buyer's deadline is the earlier.
  The order they lapsed is the order of the edges along a path and, within one event, `rank`; and which of the failures decides the breach is `decisive`, below.
  Measured 2026-11-30 on this contract, explored from day 0:

  ```l4
  `sold2` MEANS
          (PARTY Seller MUST deliver WITHIN 5 HENCE FULFILLED LEST BREACH BY Seller)
    RAND  (PARTY Buyer MUST pay WITHIN 2 HENCE FULFILLED LEST BREACH BY Buyer)
  ```

  The tick named for day 5 reaches a state that blames both.
  The state says `"breach": ["Seller", "Buyer"]`, and the tick that reaches it says who lapsed first:

  ```json
  {
    "deadline": 5,
    "first": false,
    "from": 0,
    "kind": "tick",
    "label": "time passes the deadline 5 (WAITUNTIL 6)",
    "to": 8,
    "whose": [
      {
        "action": "pay",
        "known": true,
        "modal": "MUST",
        "party": "Buyer",
        "rank": 0
      },
      {
        "action": "deliver",
        "known": true,
        "modal": "MUST",
        "party": "Seller",
        "rank": 1
      }
    ]
  }
  ```

  The same state is also reached by the tick named for day 2 and then the tick named for day 5, and along that path the buyer's edge comes first as well.

- **A `BREACH` with no `BY` names nobody, and a breach that names some parties lists only those.**
  The exception is a plain `LEST BREACH`, with no `BY` and no `BECAUSE`, on one party's `MUST`, `SHANT` or `DO`: it means what leaving the `LEST` off means, so, like a breach with no `LEST`, it names the party whose deadline was missed or who broke the `SHANT` (measured 2026-12-09 on a chain of two duties, each `WITHIN 10`, with a plain `LEST BREACH` on both: two breached states, one naming each party).
  Any other breach with no `BY` gives a state that is `breached` with an empty `breach`, and one such state can be entered by two different parties' lapses (measured 2026-12-09 on the same chain with `LEST BREACH BECAUSE "late"` on both: the one breached state was entered by the first party's lapse and by the second's).
  Where it was a lapse, the blame is the `whose` of the edge that led into it, not a field of the state.
  Where an act broke a `SHANT`, it is the `party` of that act edge, which has `SHANT` in its `modals`, and where the state was already breached and the act completed a part still waiting, it is on the edge that first breached it.
  When one breach names a party and another names nobody, `breach` holds only the named one, so a non-empty `breach` can leave an unnamed failure out.
- **A group's own deadline is not listed.**
  The `ONCE ALL HAVE ... WITHIN` of an `EVERY` is a deadline of the group, not a duty of one party, so `whose` does not list it.
  A plain `LEST BREACH` that follows it names nobody; with no `LEST`, the breach names the members who were not done by then.
  An edge into a breach that names nobody and has no `whose`, or whose `whose` lists only prohibitions that ran out unbroken, can be a group deadline missed: read the residual's reason.
- **A lost alternative is not a breach of the state.**
  When one side of an `OR` has been lost to a breach and the other side still stands, the residual starts with the breach but `breached` is false and `breach` is empty, and the lost side's party is in no state field until the other side fails too.
  Read `whose` on the edges along the path for it.
- **`deadline` is the first path's, a number, and a state visited again has more than one tick.**
  It is a JSON number (a double, as in `l4 lts --json`), so the label has the exact value of a fraction.
  The clock is not part of a state (unless `--grid`), so two paths with different clocks that reach one state share it, and the explorer takes the state's edges from the first visit and again from a visit at an earlier clock.
  The later visit's ticks are named for its own deadlines, so they are separate edges with their own `deadline`, and each is `first` in its own visit.
  No act and no state carries an instant, for the same reason.
  On the chain above, regions give one breached state where `--grid 1` gives eleven, each with its own deadline.
- **`party` and `breach` do not always spell a party alike.**
  A party the evaluator had not evaluated at the expiry is a key with `…`, or written as the contract writes it (`theLandlord`), while `breach` names the value (`Landlord OF "Ms Ng"`).
  The members of an `EVERY` before any of them has acted are all `Tenant OF …`, because the evaluator has not yet looked at their fields.
  Group by `party` only where `known` is true.
- **`modals` is the union over the instants that reach one edge, and `whose` is the first instant's that lapsed anything.**
  An act tried at several instants that all land in one state says every modal any of them matched, and the lapse of the first of them that came after a deadline.
- **Entries can print alike.**
  Two duties that differ only in a value the action pattern does not show (the members of an `EVERY` before they have acted, or two copies of a fork's duty) have the same `party` and `action`, and `rank` does not tell them apart.
- **`first` counts the ticks the explorer offered at the state.**
  A deadline the explorer could not read has no tick, and a tick past `--until` is cut, so `first` can be true on a tick that is not the earliest the contract has.
- **A lapse is not always a failure.**
  Read `modal` and the state the edge arrives at: a `MAY` window closing, or a `SHANT` running out, may discharge instead of breaching.

`--emit DIR` writes the graph for model checkers, one set of files per contract explored.
For `explore-example.l4` and one property it writes `explore_example.aut` (Aldebaran, which mCRL2 reads), `explore_example.tla` with `explore_example.cfg` and one `.cfg` per property (TLC), `explore_example.smv` (NuSMV), `explore_example.dot` and `explore_example.pnml` (a Petri net, for TAPAAL).
The properties named become the models' predicates and properties, each the set of states the evaluator labelled true, so a checker never interprets L4.
Every file also says which states are in breach, and which of those blame each party, with the `breached` and `breach` that `--json` gives each state.
The names are `breached` and, for a party the breach names, `breached_by_` and the party, spelled as an identifier (`breached_by_Body`).
In that spelling every run of characters other than ASCII letters and digits is one `_`, so `podmiot właściwy` is `breached_by_podmiot_w_a_ciwy`, and two parties spelled alike (`A-B` and `A B`) are told apart by a `_2` on the second.
The comment beside each name in `.tla`, `.smv` and `.pnml` says which party it is; read it before writing a property.
A party that no breach names has no name of its own, so a property that mentions one is refused by the checker as unknown.
In `.tla`, `.smv` and `.pnml`, `breached` is there even when nothing is breached, so "never breached" can be asked of any of them.

| file    | how a state in breach says so                                              | to ask whether a breach can be reached                                                                          |
| ------- | -------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `.tla`  | `breached` and `breached_by_Body` are operators, the set of states         | in a module that `EXTENDS` the emitted one, define `NeverBreached == ~ breached` and check it as an `INVARIANT` |
| `.smv`  | the same names are `DEFINE`s                                               | `SPEC AG !breached`, or `SPEC EF breached_by_Body`                                                              |
| `.pnml` | each name is a place, marked exactly while the net is on such a state      | `EF breached_by_Body >= 1`                                                                                      |
| `.aut`  | a self-loop on each such state, labelled `breached` and `breached by Body` | match the label, after whatever renaming your tool needs for the other labels                                   |
| `.dot`  | the node says `breached by Body` under its number                          | read it                                                                                                         |

The labels in `.aut` are not moves.
A state with no edge of its own, one the exploration did not go past, gets no loop even when it is in breach, so that mCRL2 still reports it as a deadlock; the headers of the `.tla` and `.smv` files list those states.

The question a lawyer often means is whether a party can be left with no way to comply.
In NuSMV that is `SPEC EF (!breached & AX breached)`: some position is not in breach, and every step from it is; with `breached_by_` and a party, `AX` asks it of that party.
It is true of the delivery contract in "[What the explorer tries](#what-the-explorer-tries)", because of the delivery on day 31, and of the Petitions Act model of Poland in `legalese/commons` under the literal reading of art. 7(2), but false under the purposive reading (measured 2026-12-17 with NuSMV 2.7.0).
An answer of false is about the graph, so it is no stronger than the graph.
An `UNTRIED` entry says the graph is not complete, and the absence of one does not say that it is (the cases under "[Where the region scheme stops being exact](#silent-not-on-the-coverage-line-either)").
The liveness properties that the in-process checker leaves `unknown` are for those tools to decide.

A liveness property needs to know which actors are assumed to keep acting.
`--fair NAME` gives weak fairness, in the TLA+ and NuSMV models, to every act of that actor that moves (name a party, an act's constructor, or the first words of a constructor's name, as `Alice` in `Alice buys dinner`).
No other act is fair, and a pause (an act that changes nothing) never is.
Without `--fair`, nothing is fair, so a liveness property that needs fairness fails, loudly, until you name the actor.
A `--fair` that names no act of the graph exits with status 1 and writes no file (measured 2026-10-26), because a typo would otherwise leave the actor unfair without a word.
How the three model checkers behaved on the dinner files, and the harness that compares them, are recorded in `jl4/examples/explore/brief/README.md` and `jl4/examples/explore/harness/README.md`; none of it runs in CI yet.

## Loud and silent failures

A failure is worth the words in proportion to how little it announces itself.
These are sorted by which signal carries them.

### Loud: the exit status is not 0, and the line says why

- **A contract that can be ended (exit 1).** The explorer does not follow [`UNTIL` or `EXPIRES`](UNTIL.md) yet, nor a [lasting duty](../libraries/lasting.md), which is written with `UNTIL`.
  It names the rule and says so, and still explores the other rules of the file.
- **Refused (exit 2).** An act the rules leave open has a `NUMBER`, `STRING`, `LIST` or `MAYBE` in it.
  The coverage line has `REFUSED n` and the text before it names the variable, its type and the field.
  On the dinner fixture whose record of Bob's purchase carries its time: `` `act` of type Act, constructor `ledger records Bob's purchase` (its field `recorded at` is a NUMBER, and a NUMBER has no finite set of values) `` (`jl4/examples/explore/brief/refused-number.l4`, 3 states, 4 transitions, exit 2).
- **Untried (exit 2).** A move was offered and could not be run.
  A `BEFORE` date in a contract explored from `AT 0` gives `UNTRIED 2` (measured 2026-12-30), because 0 is not a date serial.
  The run had 1 state and 0 transitions, and the same line says `frontier exhausted`.
  Nothing beyond the outset was explored.
  A move whose run stopped because the two sides of a compound read each other's records in an order L4 cannot settle is untried too, and the reason in brackets is that error, naming the record and both sides ([Deadlines and consequences](consequences.md)).
  On `jl4/tests-cli/fixtures/sibling-reads/one-event.l4`, a `RAND` whose two sides take one event, one side making a record and the other reading it at the same instant, `--until 20` gave 2 states, `UNTRIED 3` (three `PARTY P DOES go` moves) and exited 2 (measured 2026-11-13).
  The two sides of a `RAND` that read each other's records at different events are run in step and explored like any other contract: on `jl4/tests-cli/fixtures/sibling-reads/dinner-ab.l4`, Alice and Bob as the two sides of a `RAND`, `--until 100 --always "every dinner was accepted while open"` gave 18 states, `violated after 3 events` with Alice checking, Bob buying and Alice buying, and exited 4 (measured 2026-11-13).
- **A deadline it cannot work out (exit 2).** A `WITHIN` that reads an input of the rule, a local name, a ledger, a section's `GIVEN` that something may supply (a `WITH` names it in the file or in a file it imports, nothing supplies it, or it is reached through a rule), the clock or the world outside the file, or whose working out fails, has no tick: the line has `UNTRIED` and `time runs out on …`, with the reason in brackets ([A deadline written as a name](#a-deadline-written-as-a-name), above).
  One whose working out is stopped at a limit refuses the contract instead (exit 1).
- **An act that reads a section's `GIVEN` that something may supply (exit 2).** An act such as ``pay `the price` ``, where `the price` is a section's `GIVEN` the contract has not worked out yet, is untried where a `WITH` names the `GIVEN` anywhere in the file or in any file it imports, or where nothing supplies it, and, through a rule (``pay `the total` ``), always: ``UNTRIED 1: PARTY Alice MUST pay `the price` (the action reads `the price`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it)``, or ``(the action reads `the total`, which reads `the price`, …)``.
  The explorer tries an act outside the run, where a `WITH` that supplied the `GIVEN` is not seen, so it leaves such an act untried, with the reason, and does not try it at a value the run never takes (`jl4/tests-cli/fixtures/explore-actions/section-given.l4`).
  The cost, ruled by Meng 2026-11-29 (card S1, Explore Deadline Rulings): an act whose `GIVEN` nothing supplies, in a file in which a `WITH` elsewhere names it, is untried as well (`the plain deal` in the same file, measured 2026-11-29).
  Where no `WITH` in the file, or in any file it imports, names the `GIVEN`, nothing supplies it, and the act is untried too (`jl4/tests-cli/fixtures/explore-actions/section-default.l4`).
  The service's `/position` is not given this reading (card S1, Explore Deadline Rulings, condition 4, ruled by Meng 2026-11-29): it holds open every read, by an act, of a section `GIVEN` of the deployed file itself, a `WITH` or not, so it lists such an act as untried ([the ledger](ledger.md)).
  A section `GIVEN` of a file the deployed file imports is not among those it holds open.
  Where the imported file supplies that `GIVEN` with a `WITH` (the shape of `explore-imported/section-supplied.l4`), the position's answer is then silently wrong: it passes the awaited act over and lists nothing as not tried, where `l4 lts` and `l4 explore` list it as not tried (`jl4-core/test/LtsListSpec.hs`, case 9c, measured through the code the service calls, not on a running service).
  A `WITH` for the `GIVEN` in a file this one imports keeps it untried, in a rule of that file this one never reaches too (`explore-imported/section-supplied.l4` and `hop-a.l4`): it is the scan of every module the file imports, transitively, that finds it, and it is read only when the explorer has been given every module that the file imports.
  An act that reads one through a rule stays untried even in a state where the contract has worked the `GIVEN` out (``pay OF (`the total` OF 20)``), with the same reason, which is then less exact: the rule, called as the contract holds it, cannot be evaluated outside the run, and on `unstable` that act's reason is the evaluator's internal error.
  A party that a section's `GIVEN` names is read back from the contract where the contract has already worked the `GIVEN` out, as it has where a `WITH` gives it a name of an enumeration: `explore-actions/section-party.l4` explores to Bob's act, as its run has it; a record literal is not read back, and is refused as a call is.
  Where a `WITH` gives it a call the contract has not worked out, the party is refused as a party written in place is, in the next bullet.
- **A party that is a rule's input, handed a call (exit 2 only where it cannot be read back).** `PARTY who`, or `PARTY (other who)`, with `who` bound to a call such as `other Bob` that the rule was handed, is read back from what it was bound to, so the explorer tries the act of the party that call comes to.
  Where the call reads nothing a run supplies it is worked out, and the act is spelled by who does it (`PARTY Ann DOES complain`); where it reads a ledger, a rule that does, or the clock, the act is drawn under the call, which the replay works out in the run, and `--fair` and `--by` name an actor by the head of that label.
  On `unstable` it was untried with the evaluator's `Internal error: who is not in scope. Please report this as a bug.` as its reason, for every such act but the first of the file ([legalese/l4-ide#1193](https://github.com/legalese/l4-ide/issues/1193)).
  It is refused with a reason, in the rule's words, where it cannot be read back: a chain of more than eight rules each handing the next a call on its own input (`unforced-party.l4`, `ten rules deep`), a call handed on over several inputs that grows past 1000 read-backs (`unforced-party-reads.l4`), a function the rule holds that the party applies (``the party reads `f` ``), and a call that reads a section `GIVEN` a `WITH` supplies, which the replay would work out at the `GIVEN`'s default and not the run's (``the party reads `the payer`, a section GIVEN, which a WITH can supply, so it is worked out only in a run``).
  A call that stops at the evaluator's step limit leaves the act untried and the graph is drawn.
  A party written in place as a call on such a `GIVEN` (``PARTY (other `the payer`)``), or a rule that reads one, is refused in the same way, whether or not any name was replaced: the contract has not worked the `GIVEN` out, so the call would be worked out outside the run, and the act tried would be another party's.
  ``UNTRIED 1: pay (the party reads `the payer`, a section GIVEN, which a WITH can supply, so it is worked out only in a run and the act cannot be tried here)``, exit 2; for an imported rule that reads one, ``the party reads `lib other payer`, which reads `the lib payer`, a section GIVEN of section-party-supplied-lib.l4, which a WITH can supply only inside that file, so it is worked out …``.
  On `unstable` the in-place call was left out silently, with `nothing untried`, `1 act passed over` and exit 0 where the run is `FULFILLED`, and `l4 lts` said that the payment "is not this party's to do"; through a rule the act was untried with an internal error as its reason (`jl4/tests-cli/fixtures/explore-actions/section-party-in-place.l4`, `the deal` and `the deal through a rule`, measured 2026-12-23 on `unstable` and on this change, [legalese/l4-ide#1255](https://github.com/legalese/l4-ide/issues/1255)).
  A `GIVEN` is held open for a party where a `WITH` names it, in the file or in a file it imports, as an act's is, and module-wide: a `WITH` for the name in a rule the contract never reaches keeps every party that reads it untried, and so does one that is in a file the party is not in (a party that reads an imported `GIVEN` that the imported file supplies).
  The test is by spelling, as for an act: of two sections that each declare a name, a `WITH` for it keeps both open; and a rule that fixes the `GIVEN` with a `WITH` of its own counts as reading it.
  Where no `WITH` names it, the party is the same in the run and in the explorer: a party that is such a `GIVEN` itself is drawn under its own name, and `the unsupplied deal` in `jl4/tests-cli/fixtures/explore-actions/section-party-in-place.l4` is one; `explore-imported/section-party-supplied-main.l4` imports a library with a `WITH` in it, where the party is untried).
  The service's `/position` reads a party the same way, over the deployed file alone: where no `WITH` in the file names the `GIVEN` it offers the act of a party that is a call on it, as it did on `unstable`, and where one does it lists the act as untried with this reason, where `unstable` passed it over as "not this party's to do" (`jl4-service/test/LedgerRoutesSpec.hs`, `partyGivenSpec`, measured 2026-12-23 in process on `unstable` and on this change).
  A rule of the same file that reads such a `GIVEN` is not tried: the call, as the contract holds it, stops with the evaluator's internal error, as it did on `unstable`.
  Where the contract has already worked the `GIVEN` out (`the forced deal`) a party written in place is read back and tried.
  A rule that reads a `GIVEN` a `WITH` names stays untried whatever the contract has worked out, with the same reason, which is then less exact, as for an act: the rule, called as the contract holds it, cannot be evaluated outside the run.
- **An act that names a value the rule was handed or defines is tried with the value, and one the explorer cannot read back is untried (exit 2).**
  `MUST pay price`, with `price` an input the `#TRACE` gave a number, `MUST pay (price PLUS 50)`, the whole act as an input, and a name a `WHERE` defines are read back, as a party is, and tried with their value: `s0 -> s1  PARTY buyer DOES pay OF 1000`.
  A number with no terminating decimal is drawn as the division it is (`pay OF (2 DIVIDED BY 7)`), wherever it comes from, so that the label is the act that was tried, and a path that is printed can be played.
  `l4 lts` reads them the same way, in the same code, so for these acts what it lists as tried the explorer draws and what it lists as not tried the explorer says is untried (`jl4/examples/lts/act-input.l4`, run by both).
  The explorer draws fewer acts than the list lists where the act leaves a part open that has no finite set of values: `pay paid` with any `paid` that is at least the price is listed as tried by `l4 lts` and refused here (``REFUSED 1: `paid` of type NUMBER, constructor `pay` (a NUMBER has no finite set of values)``).
  What is not read back is untried: a value the `#TRACE` leaves unknown (an assumed price handed on as it is), a value an earlier event forced that has no written form (a date), and a chain of rule calls deeper than 8, and a name of another rule's environment that the price handed on, with ``the action binds `price`, which the what-if cannot choose``; a function the rule holds, with the next entry's sentence; and a value that fails to work out (`1 DIVIDED BY 0`), with "the value of price could not be worked out; the evaluator says: …" on one line, for an act that binds a variable as for one that binds none.
  A value that computes with an assumed term, or applies an assumed function, and that the contract has not looked at (`agreed price PLUS 1`, `the fee for 3`) is not a failure: the act is tried with its expression, and the contract answers for it.
  Once an event has made the contract look at such a value, it is a name with nothing to read back, and the act is untried with ``the action binds `price`, which the what-if cannot choose``.
  A reason that comes from the replay itself, for an act it tried and could not carry on with (an assumed term whose value it needs, `TODAY` with no `TIMEZONE`), is the evaluator's own text, over its lines, and the `Coverage` line spans them too (legalese/l4-ide#1447).
  An evaluation stopped at a limit is the same refusal for the act, and is remembered: the explorer does not run it to the limit again at each state.
  Where an input never ends (`spin n MEANS spin (n PLUS 1)` handed as the price), the explorer works it out before any event, and the memory limit stops it (2048 MB by default, `--max-memory-mb` changes it, `none` removes it), once for each distinct value: the act is untried with the evaluator's message, which names the flag (`jl4/tests-cli/fixtures/explore-memory/price.l4`).
  The step limit alone did not: its default is 10,000,000 steps, and a loop that keeps what it passes along holds many gigabytes by then (legalese/l4-ide#1433).
  On that fixture, measured 2026-12-27, the explorer stopped after 2.4 s at a peak of 2.3 GB, and a watcher that stops a process at 2800 MB of memory had stopped the same file, without the limit, after 4 s.
  The explorer keeps what it worked out for an expression under the expression's text, the numbers in it as they are, and its names, and not under the text alone: a number with no terminating decimal prints through a `Double`, so two different numbers print alike (`jl4/tests-cli/fixtures/explore-actions/cached-values.l4`).
  Before legalese/l4-ide#1415 an act of this kind was untried until an event had made the contract work its value out, and `sale OF 1000`, whose price was an input, had 3 states and 3 transitions with `UNTRIED 2` where it now has 4 states, 6 transitions and nothing untried (measured 2026-12-26).
- **An act that applies a function local to the rule (exit 2).** `pay (f 3)`, with `f` an input of the rule or a function a `WHERE` defines, however it is applied (``pay (`twice` WITH y IS 3)``), is untried with ``the action applies `f`, a function local to the rule, which the what-if cannot supply``.
  It was untried on `unstable` too, but with the evaluator's `Internal error: f is not in scope. Please report this as a bug.` as its reason, over four lines (`jl4/tests-cli/fixtures/explore-actions/local-function.l4`, measured 2026-11-25).
- **Positions that differ only in the clock are one state (exit 2).** The line has `UNTRIED` and `positions that differ only in the clock`.
  Under `time by regions` the state holds no clock: it keeps the countdowns, which deadlines have passed, and the order they come in.
  A position is explored from the earliest clock it was reached at, and a later arrival is taken for the same one.
  That loses something when a day fixed in absolute time is still ahead, because the earlier arrival and the later one have different time left to it.
  Take the delivery contract of "[What the explorer tries](#what-the-explorer-tries)" with a cure, `LEST PARTY Body MUST pay WITHIN 5 OF THE DEADLINE`: delivery on day 31 and on day 36 print the same position, and the graph keeps day 31, after which the Body can still cure; after a delivery on day 36 it cannot.
  A recurring duty running beside the delivery does the same, and so does a day already running beside a countdown that starts afresh.
  `--grid 1` finds 15 positions with no way to comply on the cure contract (`--until 50`) and 60 on the recurring one (`--until 40`), where the default and `--chains` find none (measured 2026-12-17; both are in [legalese/l4-ide#1088](https://github.com/legalese/l4-ide/issues/1088)).
  The entry counts the states where this can have happened and names the days.
  It is raised only for an arrival the run actually tried: on the cure contract the default run tries no delivery late enough, and names a chain of acts instead; under `--chains` it raises this entry.
  A day counts as one that may be fixed when the text writes it `OF` something or `BEFORE` a date, when it is the deadline of a window that opens on such a day (`AFTER 20 OF 0 WITHIN 10` fixes day 30), or when the lapse of such a deadline brings it into force.
  `OF THE ARMING` counts too: it is measured from when the enclosing obligation was armed, which at the outset is a fixed day.
  **It errs towards saying so**: it is raised where an arrival was dropped, a countdown had moved or a deadline had passed, and such a day was still ahead of the clock explored, and it does not check that anything was in fact lost.
  On the explorer's own test contracts it also fires on some where no edge is missing against `--grid 1`.
  The way out is `--grid 1` with `--until`, which keeps the clock in the state.
  The absence of this entry is not proof that nothing was lost: "[Where the region scheme stops being exact](#silent-not-on-the-coverage-line-either)" lists the cases known, and there may be others.
- **A norm armed behind a breach (exit 2).** The coverage line has `UNTRIED` and `(unread)`, as above: a part of the contract that the evaluator is still waiting on after a breach, and that the explorer holds no obligation for.
  Nothing was explored from it, and the state is not called terminal.
- **A bound stopped it (exit 3).** `frontier NOT exhausted`, with the number of states left.
  `--max-states 5` on `jl4/examples/explore/brief/d1-naive.l4`, a 20-state graph, printed `frontier NOT exhausted: 6 new states past the state bound 5 not added` and exited 3 (measured 2026-11-23).
  The number is of states the bound kept out, each once; before that date the same run printed 12, because the code added one for each move that reached such a state.
- **An act could not be tried at an instant the scheme chose (exit 2).** The coverage line has `UNTRIED n` and the text before it names the act and why:
  - _an instant that is not a whole number_: a deadline in the file is a fraction (`WITHIN 2.5`), or a trace starts at one (`AT 0.5`) and a deadline counted from it falls on one, so an instant the scheme needs is not whole, and only whole instants, and the instant the clock already stands at, are tried.
    The line says so in its own words, `by default only whole instants, and the clock where it stands, are tried; --grid N tries the multiples of N`: with `--grid 0.5` the 2.5 is a multiple of the step and is tried (`half.l4` under `--grid 0.5` exits 0, measured 2026-11-24).
    `jl4/tests-cli/fixtures/explore-instants/half.l4` gives 3 states, 4 transitions and `UNTRIED 1` (measured 2026-11-22);
  - _the instant cap_: one act in one state would need more than `--max-instants` instants (256 unless you say otherwise), which a grid reaches quickly: `--grid 1` on an obligation that is `WITHIN 365` needs 366;
  - _the grid's end_: with `--grid`, no deadline and no `--until`, so the clock has no end to try up to; or a clock, deadline or window opening that is not a multiple of the step.
    `--grid 1` with no `--until` used to exit 0 on such a contract; it now exits 2, which is a change to say plainly (2026-11-22).
  - _a tie through a chain of acts_: an act that starts a deadline sets the limit for the next act, so where the first act falls decides whether the second can tie with a deadline already fixed.
    The line names the acts and the instants that could put such a tie in reach (`ties through chains of acts, for PARTY U DOES u, …`), and says `--chains` tries them.
    `jl4/tests-cli/fixtures/explore-instants/room.l4` gives 344 states and `UNTRIED 5` by default (the chain, and four norms behind a breach) and 407 states and `UNTRIED 4` under `--chains` (measured 2026-12-22; they were 308 and 366, measured 2026-11-23 and again 2026-12-22, until a state kept which failure decides its breach).
    This is a change to say plainly: the explorer before these changes printed `nothing untried` and exited 0 on that file (244 states, measured 2026-11-23).
- **A rule or a property reads the day as a value (exit 2).** `HENCE IF THE JOIN EQUALS 3 THEN …` does one thing on day 3 and another on every other day, and by default the explorer tries an act only on the days when a deadline or an opening changes something.
  The line has `UNTRIED` and `the instants a rule reads`, and names what the contract reads: `THE JOIN`, `THE DEADLINE`, `THE ARMING` or `THE TIME OF THE ACTION`, or a cell in which it records one and that a rule or a property reads.
  `--grid 1` tries every whole day up to a deadline or `--until`, and is the way out; `--grid 2` and wider skip days, and say the same.
  A deadline whose length depends on the day counts too, and so does a sum with the day in it: `WITHIN (IF THE DEADLINE EQUALS 6 THEN 12 ELSE 2)`, `WITHIN (THE DEADLINE PLUS 1)`.
  Nothing is said where every whole day of every window was tried, where the day is only what a deadline counts from (`WITHIN 5 OF THE JOIN`), or where no rule that the contract reaches, and no property asked, reads the cell.
  It errs towards saying so: it does not check that another day would give another answer.
  Until 2026-12-30 it was silent, and `--by`, `--always` and `--never` could be wrong with exit 0 (legalese/l4-ide#1645).
- **A property is violated (exit 4)**, or **unknown (exit 5)**: every liveness property, and any path that fails its replay.
- **An option names nothing (exit 1).** A property that is not a rule in the file or its imports; one that takes no inputs, or that reads a ledger itself (a `RECALL` inside it would read nothing, outside a run); a `--contract` that is not a rule with no inputs; a `--fair` that names no act; an `--until` earlier than the outset (`--until 0 is before the outset at 64800, so no act could fire`); a property, `--emit` or `--fair` asked of a file with no `#TRACE` and no `--contract`.
  A property reads a ledger itself if a rule it names does, however it names it: with its inputs in order, with `WITH`, as a genitive, or through another rule, in the file or a file it imports.
  On `unstable` only a call with its inputs in order is followed, and that is a silent wrong verdict: a property that calls its reader with `WITH` or as a genitive is evaluated outside a run, where the `RECALL` reads nothing, so `--always "never taken"` says it `holds in every one of the 5 states explored` and exits 0, although `taken` is committed in some of them (`jl4/tests-cli/fixtures/explore-property-readers/` and `explore-imported/property.l4`, measured 2026-11-25); it is now refused.
- **A property input is named for a cell nothing writes (exit 1).**
  The error names the property and the cell, and says to correct the name or to name the cell with `--unwritten`.
  On `jl4/examples/explore/brief/d1-naive.l4`, `dinners cancelled` is such a cell for the properties `at most one dinner is bought` and `one dinner is bought`, because none of the brief's designs cancels a purchase.
  A run that names either property says `--unwritten 'dinners cancelled'`, and then explores as before.
  A misspelt `--unwritten` leaves the real refusal in place, since it lifts only the cell it names.
  Nothing is refused in a file where some write names its cell by an expression that is not a literal, because any cell may be written there.

- **Positions that differ only in what a name stands for (exit 2).** The line has `UNTRIED` and `positions that differ only in what a name stands for`, and `compared by name only: …` says which.
  A value handed on from round to round of a contract that calls itself is a new position every round, so past five links the explorer compares the name alone and takes the rounds for one state.
  [explore-counter-example.l4](explore-counter-example.l4) ends at 8 states and 15 transitions with ``compared by name only: `n` ``, and exits 2 ([Names the run has not worked out](#names-the-run-has-not-worked-out)).
  A breach or an environment held in a name gets the same entry, because it has no text that two runs agree on, and so does a party that the key writes by its heap address: an address is new in each replay, and two replays that allocate alike give one address to two different values (legalese/l4-ide#1375).

### Silent unless you read the output: the exit status can be 0, and the JSON says `complete`

These are all in the output, on the coverage line or the property's own line, and a script keyed on the exit status alone misses every one of them.

- **A history event no obligation took (`--from-trace`).** The coverage line has `HISTORY EVENTS PASSED OVER n` and names each event, and the JSON's `from.passedOver` lists them, but the exit status is 0.
  The graph is of the contract after a history in which that event did nothing, which may not be the history you meant ([An event no obligation took](#starting-from-a-history---from-trace), above).
- **A deadline at the history's last instant (`--from-trace`).** It has not passed, because a deadline passes only at a later instant, so the graph explores the obligation as still in force.
  The coverage line names it after `deadlines at or before`, and the JSON's `from.deadlinesNotPassed` lists it; give `--now` past the deadline to see it pass.

- **Write-only cells dropped.** A ledger cell that is written and never read is not in the state.
  Run the dinner example without naming the property:

  ```bash
  l4 explore explore-example.l4 --until 100
  ```

  It gives 7 states and 7 transitions and exits 0, and its coverage line says ``write-only cells dropped: OFFICIAL's `open at acceptance` ``.
  Two histories have become one state: `s3 -> s6` is Alice buying after Bob's purchase (the bad one), and `s4 -> s6` is Bob buying after Alice's (the good one).

  ```text
  Transitions (7):
    s0 -> s1  PARTY World DOES `Alice checks whether dinner is bought`
    s0 -> s2  PARTY World DOES `Bob buys dinner`
    s1 -> s3  PARTY World DOES `Bob buys dinner`
    s1 -> s4  PARTY World DOES `Alice buys dinner`
    s2 -> s5  PARTY World DOES `Alice checks whether dinner is bought`
    s3 -> s6  PARTY World DOES `Alice buys dinner`
    s4 -> s6  PARTY World DOES `Bob buys dinner`
  ```

  Name the property and the explorer keeps the cells it reads, and the same run has 8 states and exits 4, as above.
  `--keep CELL` and `--keep-latest CELL` keep a cell without naming a property.
  `--emit DIR` with no property named keeps the cell that every property of the file or its imports reads, and lists them on standard error, because the emitted model goes to a checker whose properties the run cannot see.
  A property is any rule that gives a `BOOLEAN`, takes only `LIST` and `MAYBE` inputs named for cells, and reads no ledger itself.
  A cell that no write names is left out of the list: it is empty in every state, and keeping it changes nothing.
  `d1-naive.l4` with `--until 75600 --emit DIR` and nothing else writes a `.aut` of 12 states, and the same run without `--emit` is 10.
  With `--emit` and a property named, only that property's cells are kept.
  On the fixture `jl4/examples/explore/brief/d1-naive.l4` the difference is 10 states against 12.

- **Ticks cut by the clock bound.** With `--until 100` the explorer does not take the move to just past the closing time.
  The line says `8 ticks past the clock bound not taken` and the JSON says `"complete": true`.
  "Complete" is relative to the bound you gave.
- **A property reads a cell that no state explored writes.** The property's line says `never written in any state explored`.
  The file's text does write the cell (a cell that no write names is refused, above), but no state the exploration reached has it written, so the property reads an empty cell and can hold vacuously.
  The verdict is `holds` and the exit status is 0.

### Silent: not on the coverage line either

- **A party written as a call on a section `GIVEN` that a `WITH` supplies has its act left out ([legalese/l4-ide#1255](https://github.com/legalese/l4-ide/issues/1255)).**
  `PARTY (other `the payer`)`, written in place, is worked out outside the run, where the `GIVEN` is not what the `WITH` gave it.
  The act the explorer tries is another party's, which the contract does not await, so it is passed over and the line says `nothing untried`, exit 0, where `l4 run` takes the run's party's act.
  The same call handed to a rule as an input is refused, with a reason (exit 2).
- **A `MUST` or `SHANT` pending in a one-party chain hides the other actors.** Every file on this page is a `MAY` at every point, which is the shape that works.
  While a `MUST` or `SHANT` is pending, the obligation waits for its one act, and an event of any other party is dropped by the evaluator.
  The explorer reproduces that faithfully, which is the trouble: in those states there is no arrow for the other actors, and nothing on the line says so.
  Measured 2026-10-26, by adding to the example a payment Alice owes the restaurant within 5 after her purchase (`PARTY World MUST` an act `Alice pays the restaurant`, `WITHIN 5`).
  In the explored graph there is no `Bob buys dinner` arrow out of a state where the payment is pending.
  The explorer offers there only the act the pending obligation names, so the other actors' acts are neither arrows nor part of the `acts passed over` count.
  Under `l4 run`, a trace in which Bob's purchase is recorded while the payment is pending never records it (`taken` is absent from the official record), and one in which it is recorded after the payment does.
  So the graph of such a contract is the graph of a world in which Bob cannot buy while Alice owes the restaurant, and a property checked on it is checked on that world.
  Keep the recurring permission a `MAY` throughout, as the files on this page do.
- **The `BECAUSE` of a declared breach on a lost side is kept in the state where the log reads it (legalese/l4-ide#1225).**
  The step log holds the reason of a declared breach when it can read it without working anything out: a text written out (`BECAUSE "went"`), or a name or a rule input that holds a text.
  A `BECAUSE` that has to be worked out (`CONCAT "w", "ent"`, a call) is not read.
  Two histories that differ only in which side a party lost, for different reasons, are told apart by the reason where it is read (`jl4/tests-cli/fixtures/explore-breached/which-reason.l4`: `carol stop AT 0, carol go AT 1` and `carol go AT 0, carol stop AT 1` are two states, each with the `BECAUSE` that `l4 run` gives it).
  Where a lost side declared a breach whose `BECAUSE` was not read, the graph says so, with `UNTRIED` and `the BECAUSE of a declared breach on a lost side` (exit 2, `which-reason-computed.l4`): the two histories are one state there, and the breach after one can show the other's `BECAUSE`, or name parties that a run does not.
  The state also keys each lost failure by where it was written and by the obligation that reached it, so that two histories that lost different sides are two states, whatever the failures print (legalese/l4-ide#1377).
  The step log says where each declared `BREACH` was written, with its module, line and column.
  The key adds the obligation whose `HENCE` or `LEST` step led to the breach (the last such step before it in the log, except a barrier member's, which reports to its join): its bearer, its place with the module, which side of each `ROR` or `RAND` it was armed inside, and the act that revealed it.
  A side is told by where its operand is written (module, line and column), innermost compound first, and not by its index, which a side that is lost changes for the others, and not by the act, which one act can reveal on either side: with a rule called from both sides, or a rule whose body is an `ROR` used on both sides of another, the operands of the inner one are written once and the outer side is what tells them apart (`lost-either.l4`, `lost-either-ban.l4`, `lost-nested.l4`).
  A lost obligation or prohibition is keyed the same way, by its module, place and side and the act that showed it missed; it was keyed by a line and column with no file name.
  An act that has a field is written in the line by its values where the machine had forced every field of it, which comparing it with the pattern of an obligation or a prohibition does (`lost-shant-field.l4`, `lost-field-literal.l4`, legalese/l4-ide#1436).
  Where it had not (a prohibition written with a bare variable never reads the act, `lost-bare-act.l4`), or where the act is larger than twenty thousand parts or shares itself (a pair of two equal references nested 25 deep is 2^25 parts to a walk that keeps no memory of what it has seen, `lost-field-shared.l4`), the machine cannot say which act it was: an act whose fields are still thunks prints with a heap address, which says nothing across two positions.
  The line then takes the act as the explorer wrote it into the path, when the path gave that party exactly one distinct act at that instant (or, where the party's text is not the one the machine wrote, exactly one distinct act at that instant), legalese/l4-ide#1528.
  Where the path gave several acts at that instant and nothing says which of them showed the failure (the step log does not carry the place of an event among those at one instant), the line holds all the acts of that instant, in the order they came (`lost-field-two-acts.l4`).
  Two histories with the same acts at that instant in the same order show the failure by the same act, and two with other acts or another order are two states, even where the order cannot matter: the graph can have more states than a contract that was written out, never fewer.
  A declared `BREACH` prints a party and a reason and not the act that led to it, so the line of a failure that led to one holds the machine's text of the act, as it did before, and not the path's: where the machine had read the act, two acts that differ in a value are two states, and where it had not (a bare variable matched it), two histories that differ only in which act it was are one state there, and the side tells the failures apart.
  Where the path has no act at that instant to go by and the machine's text of the act holds a heap address, the act is left out of the line, and where it is one that the breach prints the graph says so with `UNTRIED` and `a failure of a lost side that an act with a field revealed` (exit 2).
  Where the machine never read the act either, its text is `an unforced act`, which the line keeps; two such failures are one line, and where the act is one that the breach prints the graph says so with the same `UNTRIED`.
  No contract that the author or the reviewer tried reaches either case (a history's times are made numbers before the path is read, and a tick has no address); the code stays for one that does.
  Where the contract reaches two `BREACH` sites that may print the same party and reason, or one site that runs twice, and a position holds a declared failure of a lost side, the graph still says so, with `UNTRIED` and `lost-side failures whose BREACH sites print alike` (exit 2, `lost-alike.l4`), as it did before the key held the side: the lines do not yet tell everything apart (below), and a contract of that kind is where a reader found that they do not.
  A site runs twice when the rule that holds it is called from two places (`lost-twice.l4`, `lost-named.l4`), or sits in a local rule (`lost-where.l4`), or is called in a lambda (`lost-fold.l4`), or is passed as a value (`lost-passed.l4`).
  The sites of a contract written inline in a `#TRACE` count too (`lost-inline.l4`).
  Two sites are taken for alike unless their party or reason must differ (a `BY` or a `BECAUSE` that one has and the other has not, two different constructors or two applications of one constructor with different literals, two different texts written out): a name or a rule input can hold the same party or the same text as another, so sites that write names are named too.
  Only the sites that the contract reaches count (`lost-distinct.l4` holds a second contract with two alike sites, and is not named).
  The graphs of those contracts are as they would be without the note: each history's state says what `l4 run` says for it (`lost-twice.l4` and its siblings, 177 states, checked history by history in the CLI tests), and the note says that this is not proved for every contract of the kind.
  The state of each history says what `l4 run` says for it, or the graph says it does not, in every contract of a generated set that the explorer finishes: 90 contracts (an `ROR` of two to four sides, with a `RAND` in a side or with one side nested; one rule called from both sides, a rule whose body is an `ROR` used on both sides of another, an `ROR` that a fold builds from one written operand, and a rule that comes back to its own `ROR` through `HENCE` with a counter that ends it; a `MAY` or a `MUST` with a `HENCE` to a declared `BREACH`, and a `SHANT`; acts with and without a field, with and without one act that reveals either side; one party and two), every history of up to four distinct acts at the instants 0 and 1.
  A contract that comes back to its own `ROR` through `HENCE` with no bound exhausts the explorer's memory, as it does on `unstable`.
  Not checked: a failure that falls after the deadline by a generated contract (a `MUST` with a `LEST` to a declared `BREACH`, which those histories do not reach), and histories of more than four acts.
  **Exit 0 is not yet a promise for some shapes** (legalese/l4-ide#1457).
  A position that is already in breach does not say which side a failure was on.
  So with a side lost inside what still runs (`RAND` of a duty and an `ROR`) it can name a party that `l4 run` does not name, and the names it gives, or their order, can be those of another history.
  A position already in breach by a prohibition written with a bare variable (`PARTY carol SHANT x`) and violated by acts that have a field names the act of another history.
  Both are as they were on `unstable`; one more shape of the same issue (a barrier's breach) is noted by the `UNTRIED` entry above where the contract has sites that print alike.
  Where each waiting duty is written, the duties behind a breach or on a lost side included, is part of the state, and that splits states too.
  The places of all the waiting duties, taken together, say which side of an `ROR` each is on and how they are joined.
  This is held where a duty is inside an `ROR`, and, in a position that holds duties apart from what still runs (behind a breach or on a lost side), wherever a duty is inside an `ROR` or a `RAND`, or is that of a member of an `EVERY`, with the member's place in the list.
  The cost is states: a failure of a lost side that fell at the clock splits a state by the side that lost it (`lost-alike-order.l4` has 177 states where it had 160, `lost-shant.l4` 212 where it had 195, and `lost-either.l4` 59 where a key that did not hold the side had 56).
  A key that counted the entries into a place would grow without bound in a contract that recurs, which is why it does not.
  A `BREACH` that runs for each member of an `EVERY … UPON EACH` is declared once for each, and the log has one step for each (`lost-every.l4`).
  What the key still cannot tell is a `BECAUSE` that was not read, above, which is the same side lost for two reasons, and a violation by an act that the path does not date by a number.
  A prohibition `SHANT go w` that `go ta` violates in one history and `go tb` in another is told apart (`lost-shant-field.l4`), since comparing the act has forced its fields; where it has not, or where the act is too large to read, the line takes the act from the path (`lost-field-shared.l4`, `lost-bare-act.l4`, legalese/l4-ide#1528).
  Before legalese/l4-ide#1436 such a graph had exit 0 and nothing untried, and the breach after it could show the other's act, here and on `unstable`; before legalese/l4-ide#1528 an act that a bare variable matched was still one state whatever its field.
  That faults of this kind are small fixes and not a redesign was ruled on 2026-12-29 (item 4 of the list that GM relayed from Meng, who typed "Yes to all ten" in the GM session).
- **Two rules of one name (exit 1).** When two sections each define a rule called `NAME` that takes no inputs, `--contract NAME` refuses the bare name and exits 1, as does `l4 lts --contract` (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings).
  The language itself calls a mention of `NAME` outside both sections ambiguous (`check/ambiguous-identifier`) when the rules are of one type, and takes the contract beside a number declared with `GIVETH` (`different-types.l4`, below); with the `#TRACE` before the first section, as this page tests it, a number written with no `GIVETH` after it makes the name ambiguous (`number-no-giveth-section.l4`); `--contract` refuses the name either way (measured 2026-11-30).
  Where some rule of the name may be a contract, it lists each candidate by the name the language prints for it, with its section, and the line it is defined on, and says how to pick one (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings):
  ```
  --contract: `the duty` names more than one rule that takes no inputs, so I cannot tell which you mean:
    First.`the duty` (line 17)
    Second.`the duty` (line 23)
  To pick one, put a #TRACE with its qualified name before the first section heading (for example #TRACE First.`the duty` AT 0 WITH) and run the command without --contract, or give one of the rules another name.
  ```
  ``#TRACE First.`the duty` AT 0 WITH`` before the first section heading, and `l4 explore FILE` with no `--contract`, explores that rule (`jl4/tests-cli/fixtures/lts-sections/two-sections.l4`, measured 2026-11-30).
  Where every rule of the name is positively not a contract (two sections that give a number and a text), the refusal is exit 1 as well, but it gives each rule's type and line in place of the spellings and the way to pick one (`two-non-contracts.l4`; decided by Claude 2026-11-30, pending Meng's review).
  Two sections of one heading print alike (`` Terms.`the duty` `` twice), so the refusal lists them by their lines and says to rename one, since the qualified name is the same for both.
  Two sections with no heading print alike too, since a section with no heading adds nothing to a qualified name: they are refused in the same way (`two-unnamed.l4`; ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings).
  A section inside a section is listed by its whole path (`` First.Inner.`the duty` ``).
  A rule at the top level and a rule of the same name under a heading are not ambiguous when the two have the same type: the top-level one is taken, as the language reads a mention of it (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings).
  A rule in a section with no heading is as near as a top-level rule, since the section adds nothing to a qualified name: a top-level rule beside one of the same type is ambiguous for the language too, and `--contract` refuses it, listing both and saying to rename (`root-and-unnamed.l4`; ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings: root and section resolve as the language does).
  Beside one of another kind, a contract and a number declared with `GIVETH`, the language takes the contract, and `--contract` refuses it all the same, because under the rule below both count as at the top level and only one may (`root-unnamed-number.l4`; decided by Claude 2026-11-30, pending Meng's review).
  The rest of this item is decided by Claude 2026-11-30, pending Meng's review, and was checked against the language shape by shape: a `#TRACE` of the name before the first section, through `l4 run`, against `--contract`, on each fixture of `jl4/tests-cli/fixtures/lts-sections/`, whose header says what the language does with it (measured 2026-11-30).
  The example `#TRACE` names a rule that no other rule can be written by, under its heading or under an `AKA` name of its section (`aka-heading.l4`), and a rule that is not positively a non-contract (`top-contract-section-number.l4`).
  Where some candidates share a spelling and one that is not positively a non-contract does not, the example names the one that does not, and a line says, of the shared spelling, that to be sure of picking one of those rules it should be given another name (`mixed-spellings.l4`).
  A rule with no qualified name, one at the top level or in a section with no heading, that is not positively a non-contract: where the example is offered, a line says that to be sure of picking it, it should be given another name, and for several such rules, to be sure of picking one of them (`root-unnamed-and-named.l4`, `top-and-section-deontic-types.l4`; `top-number-section-contract.l4` gets none, since its top-level rule is a number).
  None of these lines says what a `#TRACE` cannot pick: the language also picks by type, since a `#TRACE` wants a contract, and by nearness among rules it reads as one type, a rule with no `GIVETH` among them, and this lookup models neither, so the advice is the one that always works (measured 2026-11-30: on a contract and a number under one heading, where a `#TRACE` of the shared spelling runs the contract, picked by type; and on a top-level contract with no `GIVETH` beside a section's of the same type, where a `#TRACE` of the bare name runs the top-level one, picked by nearness).
  A single rule of the name is taken, as on `unstable`, unless the checker's type for it, after looking through type synonyms, is positively not a contract: a type synonym of `DEONTIC` is a contract (`synonym-single.l4`), and a number is not.
  A single rule that is not a contract is refused with its type and line, ``--contract: `the duty` is not a contract: its type is NUMBER (line 10).``, and no longer handed to the evaluator (`single-number-top.l4`); a name whose every rule is not a contract is refused with each type and line (`two-non-contracts.l4`).
  With several rules of the name, the top-level one is taken only when exactly one is at the top level (a section with no heading adds nothing to a qualified name, so its rule counts as a top-level one: `unnamed-and-named.l4`), every one declares its type with `GIVETH`, every one is a contract, and every one has the same declared type as the language groups them by; otherwise the name is refused and every rule of it is listed.
  The language ranks by nearness only among rules of one type, and reads a rule whose type is not yet inferred as matching any (a rule with no `GIVETH` written after the `#TRACE`).
  So `--contract` refuses where it cannot tell the types apart as the language does: a contract beside a number of the same name at the top level (`two-at-top.l4`), or in two sections, where the S2 ruling already refuses the bare name and the language takes the contract (`different-types.l4`; ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings, as printed); a top-level contract beside a section's of another `DEONTIC` type (`top-and-section-deontic-types.l4`); a top-level contract typed through a synonym beside a section's typed `DEONTIC` (`synonym-root-and-section.l4`); a rule with no `GIVETH` beside one that has it (`no-giveth-top-and-section.l4`; in two sections, `number-no-giveth-section.l4`, where the language calls the name ambiguous and the refusal is the S2 ruling's); and two rules at the top level (`two-top-same-type.l4`, `two-top-deontic-types.l4`), where `unstable` takes the first.
  Some of these are shapes where the language picks one rule; `--contract` refuses them and never picks a different one.
  The opening sentence is the same for every refusal of this kind, and true of each: it names no section.
  A rule of this file and a rule of the same name in a file it imports are not told apart: the local one is taken, where the language calls the name ambiguous, a known limit that is as it was on `unstable` (`local-imported.l4`; decided by Claude 2026-11-30, pending Meng's review).
  `--contract` does not accept a qualified name (`` First.`the duty` ``): it is `no rule named …`, and a qualified `--contract` is not built (card S2: to be ruled separately).
  On `unstable`, `l4 explore --contract` takes the first in the file and says nothing of the other, and `l4 lts --contract` says `no top-level rule named …` of both (measured 2026-11-29, on unstable-20261126-1be4053); ruled by Meng 2026-11-29 (card S2, Explore Deadline Rulings) that both refuse as above.
- **No `#TRACE` and no `--contract`.** `Nothing to explore: the file has no #TRACE directive.` is printed on standard output and the exit status is 0, so a script that reads only the status sees a green run in which nothing ran.
  When a property, `--emit` or `--fair` was asked for, the status is 1 instead, because none of them could be answered.
- **An always-false guard.** An act whose guard never holds is passed over in every state, so it appears in no state and no arrow, and the only trace of it is the `acts passed over` count, which does not say which.
  The same count includes the ordinary pass-overs of a recurring permission (a purchase after the dinner is bought).
  Read the transitions for the acts you expect.
- **An event that no obligation offers.** The graph is the graph of the contract's own rules.
  If Bob's purchase is not written into the contract, no exploration varies it, and no line says it was left out.
  The cure is to write it in, as `explore-example.l4` does.
- **The times in a counterexample.** See above: the order is real and the clock times are the outset's.
- **Where the region scheme stops being exact.** Positions that differ only in the clock are merged under `time by regions` when the same deadlines have passed and the deadlines and openings come in the same order, and an act is tried only at the instants where something can change.
  Both are right while no guard reads the clock arithmetically, or compares it against a value the contract recorded.
  Where one does the line says so ("A rule or a property reads the day as a value", above).
  What it does say, loudly (exit 2): a tie that needs a chain of acts (above), a deadline or window opening that is not a whole number, and a state that needs more instants than the cap.
  What it does not say: an act whose behaviour changes at some instant for a reason that is neither a deadline, nor a window opening, nor a rule that reads the day.
  Three cases were silent and are now handled, and are listed so that the next one is looked for in the same places; a review found the first two (2026-11-23).
  A deadline started by a lapse (a `LEST` that arms a cure) is not started by an act, so no act's own offset named the tie it makes.
  Ticks are now read the way an act's successors are: what a lapse arms is learned at the tick that reveals it, and the acts tried in that state are tied with it, whether the deadline that lapsed was started by an act or was fixed at the outset (a second review found the fixed case still silent, 2026-11-23).
  A tie that needs a chain of acts through a lapse is named by default and searched by `--chains`, like any other chain.
  A deadline that only the successor holds, after an act in a position with no deadline and with no `--until`: nothing tried the act after that deadline, until the instant past the last one was added (2026-12-17, the section "What the explorer tries").
  An act whose own deadline lapses is tried at the tie with the cure that lapse arms: the cure exists only if the act is never done, unless the act's continuation arms the same deadline and the same cure again, and then the tie is real (a case a review found, `succ4.l4`).
  The explorer cannot tell the two apart without one more step of lookahead, so it tries both, and the one that is not real costs a run and says nothing (`own-lapse.l4`).
  Checked against the enumeration of every act at every whole instant, by default and under `--chains`: the lapse of a deadline fixed at the outset (the cure of a lapse at 6 that an act ties with, including inside an `EVERY` fork and an `EVERY` barrier, a cure anchored to `THE DEADLINE`, and an act whose continuation arms the same deadline and the same cure again), and two lapses in a row from one when the act is done after the first lapse.
  Checked under `--chains` (by default the chain it needs is named, exit 2): a lapse of a deadline an act started, a recurring rent with a guarantor's cure, and an outset that is a literal date serial.
  Two or more lapses in a row, with an act done before the first of them, were missed without a word until 2026-12-30 (legalese/l4-ide#1651): the tie is with a cure that no state the act is tried in has seen yet.
  The explorer now looks for such ties when it has drawn the graph, and draws it again with the instants it missed, up to three times; if some are still missing after that the line says so.
  Two positions with one state key can be at different clocks, and a deadline anchored in absolute time prints the same at every clock, so the later one first found stood for the earlier one, which can still do more: a state reached again at an earlier clock is explored again from there.
  The converse is not covered: a state first reached at an earlier clock and again at a later one is not explored again, and the two can differ when a day fixed in absolute time is still ahead; that is the entry "[positions that differ only in the clock](#loud-the-exit-status-is-not-0-and-the-line-says-why)".
  A deadline or an opening that the explorer cannot read is listed as untried, so that case is loud.
  The exact graph, for a contract small enough, is `--grid 1`.

## What the graph is not

- It is **not `l4 state-graph`**.
  That command draws the shape of one rule, from every `HENCE` and `LEST` in it, and does not run the contract, so it can draw an arrow that no run takes.
  See [State graph](STATE-GRAPH.md).
  `l4 explore` draws only what runs.
- It is **not a position marked on a map**.
  `l4 lts` says where one trace stands; `l4 explore` says where every path can stand.
  A picture of one position marked on the shape of the rule, "you are here", is still only designed, not built (the Limits section of the page on `l4 lts` says so).
- It is **not a proof for a contract it could not finish**.
  A graph that stopped at a bound, or refused an act, or left a move untried, is a graph of part of the contract, and the coverage line is how you know which part.
- It **does not decide liveness**.
  "Eventually" needs cycles under a fairness assumption, which a model checker does and this does not.
  The states are labelled, and `--emit` hands them over.
- It **does not pick an ordering**.
  Alice's check and Bob's purchase can come in either order, and both orders are paths.

## Related pages

- **[What is owed now: `l4 lts`](lts-list.md)**: one position, as a list, and the candidates the explorer tries from every position
- **[State graph and `--dominators`](STATE-GRAPH.md)**: the shape of a rule, drawn from its `HENCE` and `LEST`
- **[Regulative rules](README.md)**: the keywords, and `#TRACE`
- **[Deadlines and consequences](consequences.md)**: `WITHIN`, `HENCE`, `LEST`, and `RAND`/`ROR`
