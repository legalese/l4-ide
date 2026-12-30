# Reading what became of a norm

A contract's later terms often depend on what happened to an earlier duty.
A late fee is owed only if the delivery failed.
A second payment counts only once the first is settled.
A waiver applies only to a duty that is still outstanding.
While a contract runs, L4 keeps a record of what became of each duty, permission and prohibition in it, and the phrases on this page ask that record a question from inside a rule.

**Status (2026-12-26): the words on this page were ruled by Meng on 2026-12-26 (the cards CURED and STATES of the open rulings), and the rest of the spelling and five of the rules it describes are decided by Claude, pending Meng's review, each marked where it stands: an `AS OF` after the contract's clock is refused, `MUST` matches a norm written with `DO`, and `UNDER LEST` and `UNDER HENCE` are not checked against the module (all decided by Claude 2026-11-26); the clock and the norms of a run are kept after it, and a contract run started inside another is part of it (both decided by Claude 2026-11-27).**
**Meng ruled card CURED on 2026-12-26: option A, the words `REPAIRED` and `UNCURED`, with five conditions (a permission that merely lapsed is not a repair; the page says what the words do not cover; both can be true when several duties match).**
His note: "Against B on greppability grounds. I know `\b` but most people apparently don't."
**On card STATES he set no mark and wrote:** "Let's build B first with comprehensive tests. Then we build C and then rebuild B as a product on top of C's primitives."
So this page has one word for each state the record keeps, and nothing else yet (no order, no chains, no causes).
The tests that every word keeps its meaning against every kind of rule are in `jl4-core/test/NormLogSpec.hs` and `NormLogReadSpec.hs` ("STATES B"), and are what the later rebuild on the pattern language has to pass.
The words are in the prereleases of `l4` made from `unstable` since 2026-12-26, and in no release made from `main`.

## Words used here

A **"norm"** is one duty (`MUST`), permission (`MAY`) or prohibition (`SHANT`) as it applies to one party in one running contract.
The **"norm log"** is the record L4 keeps while the contract runs, of what became of each norm: it was armed, performed, left to lapse, failed, or repaired by a `LEST`.
A norm **"failed"** when its deadline passed with nothing done.
A norm is **"performed"** when the duty was done, a permission is **"exercised"** when it was used and **"lapses"** when nobody used it before its deadline, and a prohibition is **"violated"** when the prohibited thing was done and **"kept"** when its window ended with it not done; none of these counts as failed here.
A failure is **"repaired"** when the reparation its `LEST` armed was itself performed (or kept, or exercised: a permission that merely lapsed repairs nothing).
An **"instant"** is a time on the contract's own clock, a `NUMBER` like the times in a `#TRACE`.

## The nine questions

Each phrase is a question about a norm, as at an instant.
Each is a `BOOLEAN`: true when any norm that matches the pattern (below) is in that state.
There is one word for each state, and each kind of rule has the words that fit it:

| Phrase        | True when, as at the instant                                                                    | Asked of                |
| ------------- | ----------------------------------------------------------------------------------------------- | ----------------------- |
| `OUTSTANDING` | the norm has been armed and nothing has been decided about it yet                               | every kind of rule      |
| `PERFORMED`   | the duty was done                                                                               | a duty (`MUST`)         |
| `EVER FAILED` | the duty failed, whether or not a reparation later put it right                                 | a duty (`MUST`)         |
| `UNCURED`     | the duty failed and the reparation its `LEST` armed has not been fulfilled                      | a duty (`MUST`)         |
| `REPAIRED`    | the duty failed and the reparation its `LEST` armed has been fulfilled by the party that failed | a duty (`MUST`)         |
| `EXERCISED`   | the permission was used                                                                         | a permission (`MAY`)    |
| `LAPSED`      | nobody used the permission before its deadline                                                  | a permission (`MAY`)    |
| `VIOLATED`    | the prohibited thing was done                                                                   | a prohibition (`SHANT`) |
| `KEPT`        | the prohibition's window ended with the prohibited thing not done                               | a prohibition (`SHANT`) |

Asking a word of a kind of rule it does not fit is a check error that names the words that do: `EVER FAILED (PARTY Alice SHANT deliver)` stops at the check and says to ask `VIOLATED` or `KEPT`, instead of answering "no" on every trace.
A duty written with `DO` is asked as a `MUST`.
The two words about a failure are opposites for any one failed duty, and both can be true when several duties match the pattern (one of two instalments put right and the other not).

Meng's reason for these two words was greppability: the other pair on the card, `REPAIRED` and `UNREPAIRED`, would have made a search for `REPAIRED` find both.

## The pattern

A pattern says which norms the question is about, by who is bound, the modal, and the action:

```text
OUTSTANDING (PARTY patron MUST `return` _)
EVER FAILED (PARTY _ MUST pay _ UNDER LEST)
```

- `PARTY patron` is a bearer written as in a rule; `PARTY _` matches any bearer.
  Where a party is a record, such as `Person "Alice"`, the answers can be wrong with no error: a duty that was done is not found as `PERFORMED` under its party's name, and a failure that was put right stays `UNCURED`, also under `PARTY _` (legalese/l4-ide#1594).
  Use parties that are bare names, texts or numbers.
- The modal is `MUST`, `MAY` or `SHANT`.
- The action is the **name** of an action, with one `_` for each of its fields: a read matches a norm by the name of its action and does not compare the arguments.
  `pay _` matches every `pay` whatever the amount.
- `UNDER LEST` or `UNDER HENCE` at the end narrows the pattern to norms that a `LEST` (or a `HENCE`) armed.
  A pattern with neither matches the norm wherever it was armed.
  What follows an `UNTIL` or `EXPIRES` line is armed by a `HENCE`, whether the part ended by an act, on its last day or by a notice, so `UNDER HENCE` finds it and `UNDER LEST` does not (decided by Claude 2026-12-28, pending Meng's review).
- `AS OF <instant>` after the closing bracket asks as at that instant, in the past or now.
  An instant after the contract's clock is refused (below; decided by Claude 2026-11-26, pending Meng's review).
- `MUST` also matches a norm written with `DO`, which fails on the same terms.
  That is decided by Claude 2026-11-26, pending Meng's review: the check that a pattern matches some norm already took a `MUST` pattern to match a `DO` norm, and a read it passes has to be one that can be answered.

## Where a read may be written

A read is true or false as at an instant, so it needs one.
Inside a `PROVIDED` guard its instant is the time of the action the guard is checking (the page on [deadlines and consequences](consequences.md) names the keyword for it); anywhere else it needs an explicit `AS OF`.
Written with neither, it is a check error that says so.

A read is answered from the record as it stands when the read is reached, and only as at an instant the contract has reached.
The contract's clock is the latest instant the run has been at: the event a guard is being checked against, or the latest instant in a norm already recorded.
An `AS OF` after it asks about what has not happened yet, so it is refused by name and not answered from the part of the record written so far (decided by Claude 2026-11-26, pending Meng's review: the other way to answer it is as at the clock, which is a different question from the one written).
The clock is kept for the whole run and after it, so a read made outside any run, after a run in the same directive, is answered from that last run's norms and clock (decided by Claude 2026-11-27, pending Meng's review).
A read written with no `AS OF` in a guard asks at the event's own instant, which is never in the future.
A rule that holds a read is asked again every time something uses it, so its answer in one guard is never kept for the next.
To share a read between guards, give the rule the instant it asks at as an input, and pass the time of the action from each guard, as `pending` below does: a rule cannot reach that time itself.
A norm may read itself in its own guard with `PARTY _` and sees itself as outstanding, and so with a named party written as a bare constructor (`PARTY Alice`), which the machine knows when the norm is armed.
A party that is a record (`PARTY (Person "Alice" 30)`) is told by its whole value, `Person OF "Alice", 30`, wherever a read asks about it and wherever the log shows whose a norm is, so the answer does not depend on how far the machine had worked the party out when the norm was written.
The line for a declared breach is an exception: where `BREACH BY` names a record, the log can show a number for each of its fields (`Person OF &159@…`), which means nothing to a reader.
The machine works out a party when the norm meets an event, and a read works out what is left of the parties of norms that have met one; a norm that has met none, and has a party that is worked out (a rule input, a call), has not met its party yet, and the read stops, as described below.

```l4
GIVETH A DEONTIC Person Action
`late fee` MEANS
  PARTY Alice MUST deliver WITHIN 3
  LEST (PARTY Alice MUST pay fee
          PROVIDED EVER FAILED (PARTY Alice MUST deliver) AND fee >= 5
          WITHIN 10)
```

The delivery fails at 3, which arms the fee.
The fee counts only from 5 up, so a payment of 1 at 5 is skipped and a payment of 7 at 6 fulfils it.
The second example of the file asks as of an earlier instant: a delivery made at 4 was still outstanding as of 2.
**Example file:** [norm-log-read-example.l4](norm-log-read-example.l4)

A read shared by two guards takes the instant as an input:

```text
GIVEN t IS A NUMBER
GIVETH A BOOLEAN
pending t MEANS OUTSTANDING (PARTY _ MUST deliver) AS OF t
```

and each guard passes the time of the action it is checking as `t`.
A shared rule may also hold a constant `AS OF`, and is refused wherever the contract has not yet reached that instant when the rule is read.

## What happens when a read cannot be answered

Loud, each a named error and never a quiet "no":

- A `_` anywhere but inside a read pattern.
- A read with no instant: not in a `PROVIDED` and with no `AS OF`.
- A word that does not fit the kind of rule it asks about (above): a check error that names the words that do.
- A read beside a sibling, inside an operand of `RAND`, `ROR` or `EVERY`, that a sibling's entry made at the same event could decide (below).
- An `AS OF` later than the contract's clock, and any read made before a contract has run (a plain `#EVAL` of a read): decided by Claude 2026-11-26, pending Meng's review.
- The wrong number of `_` for the action's fields.
- Anything but `_` in an argument place, such as `pay 3`: a parse error at that argument, which does not say that only `_` is allowed.
- A pattern that names an action declared in this module with a modal no norm of the module has: it could never match.
- A bearer the machine never had to look at (a norm still waiting, whose party nothing has evaluated yet), when the pattern names one: the read stops, saying so.
  `PARTY _` is never refused for this.
- A norm whose deadline or alternative cannot be placed in time well enough to answer.
- A miss, or a violated ban, on the side of an `ROR` that lost, asked about after the settle was shown by a word that does not leave a lost side out: `VIOLATED`, or a read that counts what a lost side did and matches such a miss.
  The specification leaves a lost side's failures out of the words about failures, outstanding norms and cures (NORM-LOG-SPEC N18) and does not say what a violated ban on that side is.
- A norm on a side that an `ROR` dropped when that `ROR` was not run in step (an alternative that reads an input nobody supplied; one that could refuse, make a record or hold a barrier is run in step): its fulfilment carries no time, so a read that matches it is refused.
- `REPAIRED` and `UNCURED` of a failure whose reparation is an `ROR` that was met, when one of its alternatives is itself a compound, such as a `RAND` of two duties: the record does not say which alternative settled the `ROR`, so the read refuses, whichever side was done, and at every instant after the failure (`jl4/examples/ok/norm-log/repaired-by-a-nested-alternative.l4`).
  Where the other alternative was done and the compound breached, the true answer is yes, and L4 refuses anyway: assumed, not ruled, and recorded as legalese/l4-ide#1443.
- A read as at an instant between the group deadline of an `EVERY` barrier that was missed and the event that showed it was missed (`jl4/examples/ok/norm-log/read-at-a-barrier-deadline.l4`).
  What the miss arms, a breach or a norm, is logged at the deadline and not at that event (NORM-LOG-SPEC N8, not built; legalese/l4-ide#1445), so such a read saw a compound decided, or a norm armed, that the specification counts from the event.
  A second program written from the specification found 88 such reads in the 49,709 reads it made of contracts with a barrier, each answering `OUTSTANDING`, `UNCURED` or `REPAIRED` wrongly with no error; now each is refused by name.
- A read of `OUTSTANDING`, `UNCURED` or `REPAIRED` made inside a compound, by a guard at an event, when a compound had decided at an instant before that event (`jl4/examples/ok/norm-log/read-inside-a-decided-compound.l4`).
  The machine writes a compound's outcome after its operands have run their event, so such a read found no decision in the log: it answered `OUTSTANDING` for a norm of a `RAND` that a `BREACH` had decided at the start, and let a guard through at an event whose settle step had passed a deadline and breached the `RAND`.
  A second program written from the specification found both on fresh seeds.
  The read is now refused by name, whether or not it depended on the decision, because the log cannot tell: a read at the event that decides the compound, as the consequence of the act that follows it, is answered.
  The other six words are not refused here (but see the next section for the four that leave a lost side out): they ask what a norm's own entry says, which a compound's decision does not change (`jl4/examples/ok/norm-log/termination-beside-a-price.l4`: a power to terminate whose guard asks `EVER FAILED` of a duty, beside a price that the customer has missed, is answered).
  The refusal is on the outermost compound's outcome too, so a contract that a `BREACH` has already decided refuses every read that follows in a guard.
- A read as at an instant between a declared `BREACH`'s logged instant and the instant of the event that showed the miss that armed it (`jl4/examples/ok/norm-log/read-at-a-breach-logged-early.l4`).
  A `BREACH` that a `LEST` reaches through a compound is logged at the deadline, not at that event, and the compounds it decides with it, so such a read saw a compound decided that the specification counts from the event; found on fresh seeds by the second program, and refused by name (legalese/l4-ide#1445).
- A read of `OUTSTANDING`, `UNCURED` or `REPAIRED` made inside a compound, at an event whose stamp another event shares, when the compound's decision took effect at that stamp (`jl4/examples/ok/norm-log/read-at-a-shared-stamp.l4`).
  The second of two events at one stamp sees what the first decided (NORM-LOG-SPEC N13 and N20), but the machine writes a compound's outcome after its operands have run, so such a guard answered `OUTSTANDING` for a norm of a compound that the first event had breached, and the act it guards was matched on that (legalese/l4-ide#1456; found by a second program written from the specification, and also on #893).
  The compound's outcome carries no event index, so a decision by the read's own act cannot always be told from an earlier event's, and such a read can be refused too, wider than it needs to be (a second program found none refused in 92 reads of its same-stamp family, and the fixture has one that is).
  A read at an event that has its stamp to itself, and a shared stamp where nothing has decided, are answered.
- The two windows above (a barrier's group deadline, a declared `BREACH` logged early) refuse every word and every pattern, although only `OUTSTANDING`, `UNCURED` and `REPAIRED` were found answering wrongly in them: a read of `PERFORMED` as at an instant in the barrier's window is refused too (run, 2026-12-27).
  An independent review of these checks the same day found no quiet wrong answer, and this the one wider refusal that a run confirmed; narrowing it is legalese/l4-ide#1450.
- A read in a value that a record holds, when the value was not worked out as the record was made (its first 10,000 steps were not enough).
  It would be worked out after the run, when there is no norm log to read, so it is refused by name.

Silent, because the answer is a plain "no" with nothing to say that it is wrong:

- **A pattern that names an action an imported module declares** is not checked against that module's norms, so a misspelling of the modal answers "no".
- **`UNDER LEST` and `UNDER HENCE` are not checked against the module.**
  The check that a pattern matches some norm of the module looks at the modal and the action only, so `UNDER LEST` where no `LEST` ever arms such a norm answers "no" on every trace.
  That was left as it is (decided by Claude 2026-11-26, pending Meng's review), because the check needs, for each action, which `LEST` and `HENCE` arm it.
- **The arguments are not compared.**
  `pay _` asks about every payment, not about a payment of a given amount.
- **A permission that merely lapsed is not a repair** (Meng, card CURED, condition 1, 2026-12-26): a failure whose reparation is a `MAY` that nobody took up is `UNCURED`, and `REPAIRED` is false.
- **The acts done on the side of an `ROR` that lost still count** for `PERFORMED`, `EXERCISED`, `LAPSED` and `KEPT` (run on 2026-12-27).
  `VIOLATED`, and a read that matches a miss on the lost side, is refused by name in the same place, whichever way the four are ruled.
  In `(PARTY Alice MUST a0 WITHIN 5 HENCE …) ROR (PARTY Bob MUST a2 WITHIN 5)`, with `a0` done at 1 and Bob's `a2` at 2, `PERFORMED (PARTY Alice MUST a0)` is true: the act was done, whatever became of the other alternative.
  NORM-LOG-SPEC N18 leaves the dropped alternative's entries out of the plain `RECALL`, the counts of failures and of outstanding norms, and cures; it does not name these words, which did not exist.
  Assumed, not ruled, and asked of Meng; the four words about failures, outstanding norms and cures leave the lost side out (the next section).
- **A member of an `EVERY` barrier that failed is `UNCURED`, even when the barrier's `LEST` was performed.**
  The `LEST` is armed by the barrier's join and not by the member, so the member has nothing armed after it.
  `EVERY p IN (LIST Bob, Alice) DO a1 WITHIN 2 ONCE ALL HAVE HENCE FULFILLED LEST (PARTY Bob MUST a2 WITHIN 5)`, with Bob doing `a1` at 1, Alice missing hers and Bob doing `a2` at 4: `UNCURED (PARTY _ MUST a1)` is true and `REPAIRED` is false (run 2026-12-27).
  Assumed, not ruled.
- **A reparation that is a `SHANT`, once it is broken with nothing armed after it, is `UNCURED`, whoever broke it, even when its own `LEST` is the literal `FULFILLED`.**
  `PARTY Bob MUST a0 WITHIN 1 LEST FULFILLED` is `REPAIRED`, but `PARTY Bob MUST a0 WITHIN 1 LEST (PARTY Bob SHANT a1 LEST FULFILLED)` with Bob doing `a1` is not, and the same with Alice doing it.
  A violated `SHANT` with nothing armed after it reads as a breach, and the log does not say whether that is because it had no `LEST` or because its `LEST` was `FULFILLED`.
  Assumed, not ruled, and asked of Meng: the two should answer alike, and which way is open.
  Before 2026-12-26 a lapse counted as a cure, because a `MAY` that is not exercised is not a breach (decided by Claude 2026-11-24).
  A `SHANT` reparation that was kept still counts, which is assumed, not ruled.
  When the breach armed something and the party that failed performed it, the failure is `REPAIRED`, whoever broke the ban: `PARTY Bob MUST a0 WITHIN 1 LEST (PARTY Alice SHANT a1 LEST (PARTY Bob MUST a2 WITHIN 9))`, with Alice doing `a1` at 4 and Bob `a2` at 5, reads `REPAIRED` at 6 (run 2026-12-27).
  The party that failed is checked only for an act: a duty performed or a permission exercised by someone else in the reparation leaves the failure `UNCURED`, and a failure or a kept ban by someone else does not (a skeptic's runs).
  Assumed, not ruled, and asked of Meng.
- **Not covered by the two words about a failure**: a waiver by the other party, a payment by a guarantor (an act by someone else in the reparation leaves the failure `UNCURED`, as the bullet above says; the other steps are not checked), and a failure that went straight to a breach, which has nothing to repair it with and so is `UNCURED`.
- **`EVER FAILED` counts a failure that was later repaired**; ask `UNCURED` for the ones still standing.
- **From inside a reparation's own continuation, a failure is not yet cured**, because the continuation is part of what has to be fulfilled.
  `REPAIRED` asked there is false, and `UNCURED` is true.
  A permission that the reparation arms is inside that continuation, so a guard on it that asks whether the original failure is repaired can never let it be exercised: `REPAIRED` is false until the continuation is fulfilled, and a permission that merely lapses does not fulfil it.
  A library that arms `borrowing` after a late return and a fine writes ``PROVIDED NOT (EVER FAILED (PARTY Patron MUST `pay fine`))``, which asks whether the fine failed, not whether the lateness was cured.
- **In a contract that repeats, a failure is never repaired as a whole.**
  A reparation whose `HENCE` is the same rule leads on to the next round, so its continuation never reduces to `FULFILLED`, and `UNCURED` stays true (and `REPAIRED` false) after the late payment was made, as NORM-LOG-SPEC N8 reads "cured": the whole `LEST` continuation fulfilled.
  A lease with rent within 30 days, `HENCE` the same rule, `LEST` rent and fee within 14, `HENCE` the same rule, and an ending line `UNTIL PARTY landlord DOES end PROVIDED UNCURED (PARTY Alice MUST rent)`, lets the landlord end it on day 50 after Alice paid rent and fee on day 35.
  To ask whether what the failure left owing is still open, ask ``OUTSTANDING (PARTY Alice MUST `rent and fee` UNDER LEST)``, which is true only while the late payment itself is open.
  Putting the months beside the repair, under the same `LEST` (`LEST ((rent and fee) RAND the rule)`), does not help: the months never reduce to `FULFILLED`, so the whole is still not fulfilled, `UNCURED` is still true, and the next month's rent is now counted as owed for the failure and kept when the lease ends.
  `jl4/examples/ok/norm-log/repair-in-a-contract-that-repeats.l4` runs each.
  Whether a repair should count once its own act is done, and not when all that follows it is done, is a question of meaning, not ruled.
- **A failure, a lapse or a kept prohibition counts from the first event that observed it, not from its deadline** (NORM-LOG-SPEC N13, which compares an entry's observed instant with the instant asked).
  A `MUST` with a deadline of 5 and no event until 9 is still `OUTSTANDING` as of 8, and `EVER FAILED` only as of 9 (measured 2026-12-26: a guard `EVER FAILED (...) AS OF 8` stayed false at an event at 9, and `AS OF 9` held).
  So `AS OF` the instant after a deadline asks about the record as the machine had it, which is outstanding unless an event fell between.
- **A norm that an ending dropped answers "no" to all nine words.**
  When [`UNTIL` or `EXPIRES`](UNTIL.md) ends a part of a contract, what was pending in it is neither outstanding nor failed, and no word asks about it (assumed, not ruled, 2026-12-27).
  A reparation that the ending keeps is still the same norm, and one whose next step the ending dropped is not a repair.
  The ending line itself is a power and not a permission, so no question sees it either: ask whether the contract has ended by what follows the ending.
- **A permission with no `WITHIN` never lapses.**
  An unused right stays `OUTSTANDING`, so "was it not used" is `NOT EXERCISED` as at an instant, and not `LAPSED` (measured 2026-12-26: `LAPSED` on a `MAY` with no deadline stayed false at an event at 50).
- **Not askable, because the record does not keep it** (Meng, card STATES, condition 3, 2026-12-26): whether a violated prohibition was made good; whether a right was claimed without its conditions being met, which leaves no trace; which emergency or which right it was, because the arguments of an action are not compared (`pay _` asks about every `pay`).
- **There is no order, no chain and no cause in a read yet**: "performed before the second payment", "the one that armed this" and "because of" are for the pattern language that the words will be rebuilt on (card STATES; not built).

### After a choice is settled

When one side of an `ROR` settles it, the side that lost is gone for `OUTSTANDING`, `EVER FAILED`, `UNCURED` and `REPAIRED`, from the instant of the event that showed the settle (NORM-LOG-SPEC N18, ruled 2026-10-26): a duty of the lost side is not outstanding, and its failure is neither counted nor cured.
A read made before that instant sees the lost side as it stood, and asking later what a reader saw at an earlier moment gives the answer it got: a miss that the lost side made before the settle counts for an `AS OF` before it.
A miss on the side that won is a real miss and counts.
`jl4/examples/ok/norm-log/read-after-a-choice-settled.l4` has each case.
The four words about what was done count the lost side's acts, which is asked of Meng (above), and an `ROR` that was not run in step has no instant for its settle, so a read of its norms is refused (above).

### How often it refuses

Measured on 2026-12-27 with a second program written from the specification, which made 80,000 reads of 2,000 random contracts (nested `RAND` and `ROR`, `LEST` under `LEST`, `EVERY`, rules used twice, many of them with a literal `BREACH`) and compared each with L4's.
Of the reads it could answer, L4 answered 91% and refused 9%, and no answer it gave differed from the specification except in the open questions on this page.
The mix is heavy in breaches, so 9% is not a figure for ordinary contracts: most of the refusals are of contracts that had already breached or of a compound that was settled, as the table shows.
The refusals depend on what the contract had done at the read:

| the contract at the read                                                            | refused |
| ----------------------------------------------------------------------------------- | ------- |
| no compound has decided                                                             | 0.2%    |
| a `RAND` or `ROR` inside the contract has decided                                   | 6.9%    |
| the contract itself, a top `RAND` or `ROR`, has breached, and no part inside it has | 18.4%   |
| the contract itself has breached, and a part inside it has decided                  | 24.4%   |

By family, of all the reads it could answer: 4.9% were reads of `OUTSTANDING`, `UNCURED` or `REPAIRED` made inside a compound that had decided earlier; 1.8% were refused because a fulfilment carries no instant (mostly an `ROR` settled by a literal `FULFILLED` alternative at arming, or by a lapse or a kept ban with no act); 1.3% were beside a `RAND` that had breached while a part was still open; 0.4% were misses on a side that lost, refused by name (above); 0.4% were beside a sibling's entry made at the same event; 0.3% were as at an instant in a barrier's window, or before a breach that was logged early (below).
A read of one of those three words made after a compound has decided is refused by name, whether or not the decision bears on it, when it matches a norm of the log: the log cannot say which compound a read depends on, and the machine writes a compound's outcome after its operands have run.
A read whose pattern matches no norm of the log (no norm of that action and modal for the party it names) says "no" whatever any compound decided, and is answered; it used to be refused beside a decided compound (legalese/l4-ide#1450).
The other six words are not refused for that reason; `EVER FAILED` is the exception for a fulfilment of an `ROR` that settled a choice (next section).
Nor is the ending line of an `UNTIL` after a breach: [it is answered](UNTIL.md#ending-for-cause), because the breach stands whatever it says.
The way out is to ask as at an instant before the decision, with `AS OF`, which is answered, or to ask before the compound decides.
The contract written as it usually is, a duty with its repair, a power to end whose guard reads the duty, and a price beside them under a `RAND` (`jl4/examples/ok/norm-log/termination-beside-a-price.l4`), was measured on its own: 1,050 such contracts, 39,360 reads the program could answer, 10.5% of them refused and all the answered ones agreeing with the specification.
None of the 15,914 reads made while the contract had not breached and nothing inside it had decided was refused, and 17.6% of the 23,446 made after the contract had breached or something inside it had decided were.
Guards written inside the contract: 16.8% of the 2,600 runs in which a guard was evaluated had a guard refused (a run counts if any of its guards was refused, so this is not comparable with the share of reads above).
On the same seeds, before the change that answers a read that matches no norm, 20.0% of the reads and 24.8% of the guard runs were refused; with that change alone, 15.4% and 19.0%. These figures were measured before the refusal of a read at an event that shares its stamp with another (legalese/l4-ide#1456), which costs 0.05% of the reads answered on the standard mix. "Has breached" in the table is the program's "wrapper decided".
What is left refuses mostly (about 6% of the reads) where a read depends on a compound that really had decided: writing a compound's outcome at the event that decides it, instead of after, would answer them, and giving the outcome a scope, so that it is compared only with the reads that depend on that compound, was built and measured and answered 14 reads of 63,607 more (legalese/l4-ide#1450).

## Beside a sibling

A read may stand inside an operand of `RAND`, `ROR` or `EVERY`, and then it is answered from the record as the operands left it at earlier events, with the deadlines that the event shows have passed settled first, in the order they passed.
A read that a sibling's entry made at the same event could decide is refused, by name: L4 does not answer from a sibling's entry made at the same event, because which sibling ran first would then decide the answer.
The entries of the read's own side are not a sibling's.
It is the same check that a `RECALL` has between two sides, extended to the record (assumed, not ruled, where it goes past NORM-LOG-SPEC N19: a cell is an action's name, so an entry for another party of the same action at the same event also stops the read, which it need not).
To avoid it, ask as at an earlier instant, read after the event, or put the read on the side that writes the norm.
`jl4/examples/ok/norm-log/treaty-article-4.l4` is the case that asked for this: one State may suspend a right in an emergency, and another's right to object counts only once it did.
`jl4/examples/ok/norm-log/read-beside-siblings.l4` is a table of reads beside writes, with the sides written both ways round: `OUTSTANDING` and `EVER FAILED`, against a permission that is exercised and a duty that lapses, under `RAND` and `ROR`; `read-beside-every.l4` does the same for the members of an `EVERY`.
A read of `UNCURED` or `REPAIRED` is filed under the action it names and under every action a failure of it armed, because whether a failure is repaired is read from the fates of what its `LEST` armed; and a compound that decides at the event (an `AND`, an `OR`, an `EVERY` barrier) is a write that a read of any norm inside it can depend on, so it stops such a read in either order, unless the read matches no norm of the log (above), which says "no" whatever any compound decided.
Everything that replays a contract the way `l4 explore` does refuses a module that reads the record, and says so: a read is answered inside a run of the contract, which that replay does not start, so each move whose guard reads it would be dropped and the graph would look more complete than it is, and a state does not keep the record (checked 2026-12-26: the page's own `late fee` example explored to 2 states where the same file without the read has 4).
Those are `l4 explore` in every mode, `l4 lts`, and the instance ledger of `jl4-service` (below).

## When the record is kept

L4 keeps the record only for a contract that reads it: running a module that contains a read switches it on.
A read written in a module that is imported switches it on too: a contract that the importing file runs keeps the record, and the read is answered from it.
Each contract run in one directive (two `EVALTRACE`s in one `#EVAL`) keeps its own record: a read in the second does not see the first's norms, whether or not the first saw an event.
A run that goes on from an earlier one, `EVALTRACE` applied to what an earlier `EVALTRACE` returned (a trace cut in two calls), does not have that run's record either, and a read there would answer "no" about what the first call did.
So a read in such a run is refused by name ("this run goes on from an earlier one, whose record it does not have") when the earlier record holds an entry for an action and modal the read matches; where it holds none, for example a rule armed only in this run, the read is answered (decided by Claude 2026-12-26, pending Meng's review: telling whether the answer could turn on the earlier record exactly would cost more than comparing the action and modal, so it is refused whenever it might).
`jl4/examples/ok/norm-log/treaty-article-4.l4` cuts the treaty at each event: the whole trace answers, the cuts after the first three events refuse, and the cut after the last has no read left to make.
A contract run started inside another one (an `EVALTRACE` written in a guard or a `LEST`) is part of the run that holds it: it reads that run's norms and they read its (decided by Claude 2026-11-27, pending Meng's review: keeping a stack of runs needs a ruling on what an outer read sees of an inner run's norms).
A named inner run that reads is run again by each outer run that uses it, and writes its norms again: probed with two outer runs of one directive that share one inner run, its norm was written once for each, where a run named once and used twice at the top is run once.
Whether two uses inside one outer run do the same was not probed.

## Where the read has been run

Through `l4 run` (`#EVAL` and `#TRACE`), by the tests and the example on this page.
Each other place that runs a contract was probed with a module that reads, on 2026-12-27:

- **`l4 explore`** (plain, `--from-trace`, `--by`, `--emit`) and **`l4 lts`** (the list, `--steps`, `--json`) refuse, by name.
- **The instance ledger of `jl4-service`** refuses to create an instance of a contract that reads, by name, with a 422, so there is no instance to propose an act to or to ask the position of; the ledger's MCP tool calls the same replay and was not run.
  Before that it took the instance and recorded an act the contract had taken as "passed over: no obligation in force took it", with a 200, and answered 503 once a deadline had passed, blaming the deadline's arithmetic: the replay behind it cannot answer a read.
- **`l4 run`'s note on events passed over** (legalese/l4-ide#1232) uses the same replay, and had named every act of a history in which both were taken.
  For a contract that reads it is not made, and the note says so under a `FULFILLED` trace that has an event: "Events passed over are not checked for a contract that reads the norm log".
- **`l4 state-graph` and `l4 export bpmn`** extract the graph from the text and replay nothing: the guard is written out, as an edge label (`IF EVER FAILED (…)`) and as a BPMN condition.
  The editor's state graph and the WASM API call the same extraction; they were not run in an editor or in a browser.

Not run with a read in it: `l4 batch`, the REPL, the stateless evaluation routes of `jl4-service`, and the WASM build's evaluator.
What each does with a read is not known yet, so do not rely on a read there until this page says it has been run.

## See also

- [Deadlines and consequences](consequences.md): `PROVIDED`, `HENCE`, `LEST`, and the time of the action.
- `specs/todo/NORM-LOG-SPEC.md` §6.5: the decisions behind this page, and what is not built.
