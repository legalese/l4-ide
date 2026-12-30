# Ending a running part of a contract: `UNTIL` and `EXPIRES`

What is built, for a reader who starts from `main`: [`specs/as-built/until-and-expires.md`](../as-built/until-and-expires.md), checked against `unstable` 3e958e4345 on 2026-12-29.
From here on: the design record. Where it differs from that page, the page is right; but what the page calls ruled and not built is as it is ruled here (§1.4 and §1.8).

**Status: ruled and built, but for what §8 lists as open.**
At 2026-12-28 the table of §6.1 runs as a test (`jl4/tests-cli/fixtures/endings-by-place/`): eleven questions are open (§1.7), and 254 of its cells are pending repairs of the build (legalese/l4-ide#1481, #1490 and #1509; §6.4).
The rulings of 26 December 2026 fix what it is to mean and how it is written (§1).
At 2026-12-29 Meng ruled on how an `or` ends (§1.8), to be built in two steps.
Step one is built (both warnings run at `unstable` 3e958e4345): the words (a last day belongs to a term), the warning at check for a side of an `ROR` dated after the last day and for a lone duty dated after it, the information at check for a ban that ends with the term, and the page for authors.
Step two is ruled and not built: the equation (a last day on a whole `ROR` is that day on each side) and the note that names a ban or a permission that ended.
Only step two changes what the build answers (§1.8).
The counts above were counted again on 2026-12-29 at `0cbab64917`, before step one: 11 open questions; 254 `-- PENDING #` cells, 241 on #1481, 12 on #1490 and 1 on #1509; 79 files.
The cases of §4, §5 and §6 were first run on a trial build, which was not merged, and run again on the build: the answers are the same.
The page for authors is `doc/reference/regulative/UNTIL.md`; the examples are `jl4/examples/ok/until-and-expires.l4` and, for `l4 lts`, `jl4/examples/lts/endings.l4`.
The "today" results in §4 and §5 are from before the build: they were run on 26 December 2026 with `l4` built from `unstable` at `9cae13652` with #1395 merged into it; #1395 landed the same day as `3ace4c6e3`.

This page owns the subject: a later ruling on it is recorded here.
It answers part of issue #1201, and §5 says which part it does not.

**Words used here.**
A _part_ is any piece of a contract that stands as a contract by itself: one duty, or several joined.
`a RAND b` asks for both `a` and `b`, and `a ROR b` for either; `MUST` is a duty, `SHANT` a ban, `MAY` a permission.
`HENCE` says what follows when a duty is met or a ban is kept, and `LEST` what follows when a duty is not met or a ban is broken.
A _trace_ is the list of dated events a contract is run on, and `WAITUNTIL 100` in it says that day 100 has come and nobody did anything.
`COMMIT` writes a fact on the record that the parties share.
CSL is the contract language that L4 descends from (Tom Hvitved, _Contract Formalisation and Modular Implementation of Domain-Specific Languages_, PhD thesis, University of Copenhagen, 2012).

## 0. In one page

A contract of sale can be cancelled by the buyer.
The seller misses the delivery date, day 10, and the buyer cancels on day 50.
The nearest thing that could be written without it is "the sale, or else the buyer may cancel", `` `the sale` ROR (PARTY Buyer MAY terminate) ``, and L4 answers `FULFILLED`: `ROR` offers the cancellation as another way of performing, so the missed delivery is forgotten.

`UNTIL` ends a running part of a contract at an act, and keeps what had already gone wrong in it:

```
UNTIL PARTY Buyer DOES terminate
  `the sale`
HENCE PARTY Seller MUST `return the deposit` WITHIN 30
```

- The part, everything under the heading, runs as it would alone, up to the first act that matches the ending line.
- A breach dated before that act stands.
- What is still pending in the part is dropped, with a note that names it, except what follows from an earlier failure, such as damages.
- What follows the ending, the `HENCE`, runs from that act, also when the part had already been breached, but not when it had already been fulfilled.
- A clause that is meant to outlive the contract is written beside the part, joined with `RAND`, and is not touched.
- If the act never happens, the part is judged as if the line were not there.

`EXPIRES` ends a part when a day is over, whether the day is fixed at the start or named in a notice (§6):

> The last day is the deadline of whatever has none. When it is over, the term ends as if it were cancelled then.

```
EXPIRES ON end
  WHEN PARTY Recipient DOES `give notice` end PROVIDED `gives 45 days` end (THE TIME OF THE ACTION)
  UNLESS PARTY Recipient DOES `withdraw the notice` end WITHIN 5
    `the services` RAND `the notice clause`
HENCE PARTY Recipient MUST `pay the termination charges` WITHIN 30
```

## 1. The rulings

§1.1 to §1.6 are Meng's, of 26 December 2026, and §1.8 is his, of 29 December 2026; §1.7 is what is not ruled.
§1.1 to §1.4 are marks on the "Open Rulings" bench (claude.ai artifact `H5KduqPLFBoPaZtsB8pQGc`, collection `gm-openrulings-1226`), read from the store.
The conditions are the cards' own words, except that "you" is written "Meng"; the notes are Meng's, word for word.
§1.5 and §1.6 are answers given after the trial, at 05:29:07Z (_"Yes to all; with your updates on questions 2 and 4"_), 05:32:56Z and 05:33:27Z.

### 1.1 UNTIL: accept, option A

One new word, `UNTIL`, for any part of a contract, and not a line on a single `SHANT` or `MAY`.
Note: _"Does this give us parity with the equivalent operator from LTL/CTL or do we need strong and weak forms of until?"_ (§3 answers it.)

1. Nothing that can be written today changes its meaning. A prohibition with no deadline still never ends on its own.
2. Only the future is cut off. A breach dated before the closing act stands. What is still pending inside the part is dropped, except as card OWED says. What follows runs from the closing act.
3. The first step is a trial build that runs the twelve before-and-after cases of the design, with the part on its own and beside other duties, against today's rules for ROR. If it needs RAND or ROR to behave differently, this comes back to Meng.
4. If a closing line depends on a fact that may not have been recorded yet, L4 refuses to run rather than guess.
5. The explorer, the diagrams, the ledger and the service all show the closing line, in the same piece of work. The explorer warns when a closing act can never happen.
   (The explorer's part is not built: `l4 explore` refuses a contract with an ending, §8.)
6. A deadline on a closing line limits when the power may be used and does not end the part. The checker says so wherever one is written.
   (As built, on an `UNTIL` line; nothing is said of a `WITHIN` on the `WHEN` line of a notice.)
7. The checker warns in two places. When a contract is ended by ROR and a bare MAY, it names UNTIL. When a ban stands inside a part whose own closing act it forbids, it says so. And `a RAND b UNTIL e`, with nothing to show what it covers, is refused, unless card WHERE leads elsewhere.
8. New: the specification says how each row of the table in #1201 comes out, and a repayment made out of turn, and names what A cannot express.
9. The ruling gets its own specification, and the documentation page ships with the feature and quotes a real encoding.
10. An accept binds the meaning, not the spelling. Where the words go is card WHERE; ending on a date is card EXPIRES.

### 1.2 OWED: accept, option A

When a contract is cancelled, damages for an earlier failure are carried over with their original deadline; a price or other follow-on duty is not.
No note.
Ruled 29 December 2026, not built: condition 5 of §1.8 narrows this to the parts in which no side of an `ROR` is let go.

1. When a cancellation happens, a note names each duty that was kept and each that was dropped, who owed it and by when. The documentation shows how a repayment ends a duty to put something right.
2. Where a cancellation could drop a payment, the checker says so when the file is checked, so that the drafter can keep it or let it go on purpose.
3. A promise meant to outlive the contract is written beside the part that can be cancelled, gathered under one name. There is no "cancel everything except these" form.
4. What follows a MAY that merely lapsed is not damages.
5. The keyword for what is carried says what it keeps. THE ACCRUED would fit B, not A; under A we choose a plainer word and show Meng.
6. The clauses that survive in two or three real contracts are tried first. One that fits none of this comes back to Meng.

### 1.3 EXPIRES: accept, option B

A term can end on a date or after a length of time, spelled `EXPIRES ON` a date and `EXPIRES AFTER` a length of time.
Note: _"Ok but seems a bit hard to teach given the long list of rules explaining its behaviour. And how is this different from using the keyword UNTIL in place of the EXPIRES?"_ (§6.)

1. The last day is inside: an act on 31 December counts.
2. A duty that was due by then, or that has no date, and was not done, is a breach.
3. A duty already triggered but due later stays owed, with its own deadline. So do damages for an earlier failure.
   **Changed after the trial** (§1.6): a duty due later is dropped, with the note and the warning; what follows from an earlier failure stays owed.
4. Bans, permissions and anything not yet triggered end. A note names what ended unfinished.
5. This differs from a cancellation on the same day (card CLOSING, condition 1). Running out lets the whole last day pass; a cancellation comes while there was still time.
6. Dates and "2 years" work where the trace starts on a date, and are refused with a reason where it does not. The service refuses an end date until it is decided what a contract's day means there.
7. A term may both expire and be cancelled; whichever comes first ends it.

### 1.4 CLOSING: accept, option A

An act that both breaks a promise and ends it is not a breach: the act that ends the promise is not judged by it.
Note: _"This is an acceptable default but let’s not foreclose the other design — if the drafter intends a B interpretation can we still give a cookbook way of doing it?"_ (Case 13 in §4 is that recipe.)

1. Under A and under B: a duty whose last day is the day of the cancellation is dropped, not breached. A cancellation one day later leaves the breach standing. This differs from a term that runs out (card EXPIRES), which lets the whole last day pass.
2. L4 prints a note when an act ends a promise that would also have forbidden it: "discharged by the act it forbids".
   (Not built, seen on 2026-12-29: the run prints no such note, legalese/l4-ide#1604. `l4 check` warns, `lint/ending-act-is-forbidden`.)
3. The documentation shows how to keep the claim: a separate ban beside the promise. It also says that a right that arises on lateness opens the day after the deadline, and that B was considered.

### 1.5 WHERE: a heading, and a line inside a ban

On the card no option was marked: _"Ok let’s do a trial!"_
The trial wrote one lease in five forms and ran them on ten traces; the four that can say the whole lease gave the same answers.
Then ruled:

- The ending is a **heading**, with the part indented under it and the `HENCE` in line with the heading.
- **Shorthand, on a ban only**: `PARTY Tenant SHANT sublet UNTIL PARTY Landlord DOES terminate`, with the ban's own `LEST` after it if it has one.

A line inside any other duty is refused, with a message that names the heading.
The part may be a name, so a drafter who wants the ending after the part writes the part as a rule of its own.

### 1.6 EXPIRES and notice

- **The rule for an ending on a day** is the sentence of §0. It replaces EXPIRES's condition 3 for duties due later. What follows from an earlier failure is kept.
- **An ending on notice is wanted, under the same rule.** The part listens for the notice in its own heading, and what the notice itself sets off is a permission of its own: _"Yeah I think B is good."_
- **A notice can be withdrawn**, where the contract allows it: _"And then the scheduled maintenance can itself be cancelled so we need to support that too"_.
- **`ANY PARTY`** may stand in an ending line in place of a party's name: `UNTIL ANY PARTY DOES …`.

- **What follows an inner ending** is dropped with the rest when a part round it is ended (§6.5).
  Asked as: "a deposit already due is dropped with a warning when a larger agreement ends, unless the drafter writes it beside that agreement. I recommend yes."
  Answered at 13:02:55Z: _"I take your recommendation on 1"_.

`EXPIRES ON` is ruled (§1.3). The words `WHEN` and `UNLESS` are the trial's, and not ruled.

### 1.7 Not ruled

Assumed:

- Each ending line may have a `HENCE` of its own (§2.1).
- When all in a part was done before an act ends it, or before a notice is given, there is nothing left to end: what follows does not run, and a note says so, except that a notice given while an earlier notice stands counts if something follows the earlier notice's last day (§6.3 rule 11, Q7). A day fixed at the start is different: it comes in any case, and what follows it runs.
  So a part with a last day that something follows is not over before that day, and an act or a notice that comes earlier ends it, and what follows that act or notice runs.
- A duty with no date that arises only because the last day is over never starts, and nor does a part whose fixed last day is over before it begins (§6.1).
- Where a remedy ends, and which failures count (§2, rule 4).
- The rules for several notices and for a withdrawal, in §6.3.
- What a reader could take two ways is refused, with a message that shows both: a `RAND` or `ROR` after a heading that is not in brackets, a line that ends the last of several rules joined on it, and a `HENCE`, `LEST` or `WITHIN` that stands left of the part and is not the heading's own `HENCE`.
- A last day that nothing follows is not waited for: a part in which all is done is `FULFILLED` at once (§6.1).

Open questions, as at 2026-12-28.
The table of §6.1 runs every cell against the build.
These are the answers that this document does not give.
The cells that depend on Q1, Q2, Q3, Q10, Q12 and Q13 are marked `OPEN Qn` in the table, which holds what the build does today, so that a ruling changes those cells (20 cells that also rest on Q12 carry the label of Q1, Q3 or PENDING instead); Q4's example is among Q2's cells.
The cells of Q5, Q6 and #1501 are counted and not judged; Q7 and Q11 have no cell.
Every example but Q13's is under `EXPIRES ON 10`, with nobody doing anything, so that the last day is the only thing that happens.

- **Q1. Is a failure on the last day itself an earlier failure, so that its remedy is kept after the end?** (§2 rule 4 and §6.1; 8 cells)
  `PARTY Alice MUST a1 WITHIN 10 LEST (PARTY Bob MUST a2)`.
  Today: it is, and Bob's `a2` is kept after the end, so the result is open.
  The other answer: the failure is part of the end, and `a2` goes with the part.
- **Q2. Is a duty with no date, beside a duty due on the last day or beside another duty with no date, due on that day too?** (§6.1; 196 cells)
  `(PARTY Alice MUST a1 WITHIN 10) ROR (PARTY Bob MUST a2)`.
  Today: both fail on day 10, and the `ROR` with them: `BREACH`.
  The other answer: `a2` is dropped, not failed, so `a1` fails alone, as a duty due before the day does beside a side due after it (§6.1 table), and the result is `FULFILLED`.
- **Q3. Does a side that fails on the last day, and has a remedy, spare a duty with no date beside it?** (§6.1; 16 cells)
  `(PARTY Bob MUST a2 WITHIN 10 LEST (PARTY Bob MUST a8 WITHIN 5)) ROR (PARTY Alice MUST a1)`.
  Today: `a2` fails on its day, `a1` fails with it, and `a8` is kept: the result is open.
  The other answer: `a1` is dropped. This is Q2 with a remedy on the dated side.
- **Q4. What does it mean for a side that is itself a compound to be open after the last day?** (§6.1, the `ROR` bullet; the `RAND`, `EVERY`, `ROR`-in-`ROR` and inner `UNTIL` cells)
  `(PARTY Alice MUST a1) ROR ((PARTY Bob MUST a2 WITHIN 10) RAND (PARTY Bob MUST a3 WITHIN 14))`.
  Today: the `RAND` is lost on day 10, because `a2` is due then, so `a1` fails and the result is `BREACH`.
  The other answer: any later part keeps the `RAND` open, so `a1` is dropped and the result is `FULFILLED`.
  The other cells of those shapes carry the reading that the build and the second program share, and are judged; a ruling on Q4 could move any of them.
- **Q5. A permission or a ban with no date, as one side of an `ROR`, beside a duty that is due on the last day or has no date: is the `ROR` broken?** (§6.1; legalese/l4-ide#1502; 32 cells, counted and not judged)
  `(PARTY Bob MAY waive) ROR (PARTY Alice MUST pay WITHIN 10)`.
  Today: the `ROR` is `FULFILLED`, because the permission only lapses, and Alice's failure is logged, as the failure of any side of an `ROR` that is not broken is (§2).
  Reading 1: the failure counts, and the result is `BREACH`, as it is when the permission is a duty.
  Reading 2: the lapse of the permission counts as a side that was not failed, and the `ROR` is `FULFILLED`, as it is today.
  Answered where §1.8 reaches (condition 5; ruled 29 December 2026, not built): the shapes of this question that have a remedy.
  The shape above has none, and §1.8 condition 6 left it open.
  ANSWERED 2026-12-30 for a permission, see card OR3b in `NORM-LOG-SPEC.md` §6.1: reading 2, as today.
  A ban that was kept to the end is read the same way (assumed, not ruled: the card asks about a permission).
- **Q6. Does an `EXPIRES` with a later day, inside a side, give a duty with no date its own day?** (§6.5; 8 cells, counted and not judged)
  A side `EXPIRES ON 20 (PARTY Bob MUST a2)` beside `PARTY Alice MUST a1`, in an `ROR`.
  Today: `a2` has the outer last day, 10, and fails on it with `a1`.
  The other answer: `a2` has day 20, so it is open after day 10 and `a1` is dropped.
- **Q7. A notice given while an earlier notice stands.** (§6.3 rules 5 and 11; legalese/l4-ide#1482)
  Today the build counts the second notice when something follows the first notice's last day, because that day keeps the part open, and rule 5 decides which counts.
  When nothing follows, the part is `FULFILLED` once all in it is done, and a second notice does not change the result.
  No note says which last day stands: a note of that kind was tried and left out, because it could name a day that was not the one that stood.
  The question is whether a notice should be ignored whenever an earlier one stands.

- **Q10. A duty with no date beside a side due after the last day, and a remedy of its own: does it fail to the remedy?** (§6.1; 8 cells)
  `(PARTY Alice MUST a1 LEST (PARTY Bob MUST a8 WITHIN 3)) ROR (PARTY Bob MUST a2 WITHIN 14)` under `EXPIRES ON 10`, nothing done.
  Today: `a1` fails to its `LEST`, `a8` falls due on day 13, and the result is open until then; if `a8` is not done the result is a breach by Bob.
  The other answer: §6.1 says that such a duty is dropped, so nothing follows from it and the result is `FULFILLED`.
  The sentence speaks of a breach, and failing to a remedy is not yet one.
  Answered where §1.8 reaches (condition 5; ruled 29 December 2026, not built): a late fee for a side that failed goes with the `ROR` once another side is let go, as `a8` goes in the example above when `a2` is let go.
  What the equation does not reach stays open.
- **Q11. Which of two endings that fall on the same day comes first?** (no cell in the table)
  An ending inside a side whose `HENCE` is a breach by Alice, in a part that itself ends on the same day, beside a duty of Bob's with no date.
  Today: the `HENCE` runs, and the result is a breach on that day, by Alice and by Bob.
  The other answer: the outer ending comes first, the inner part is cut off with a note, and its `HENCE` does not run.

- **Q12. A remedy for an earlier failure that has no date of its own: does it stay owed with no end, or does the last day become its deadline?** (§6.1; 34 cells, and 20 more that rest on it)
  `PARTY Alice MUST a1 WITHIN 3 LEST (PARTY Bob MUST a2)` under `EXPIRES ON 10`, Alice does nothing and the trace runs to day 11.
  Today: `a2` is kept, and the result is open with `Bob MUST a2`, with no day by which it ends; the same for a permission or a ban named as the remedy.
  The other answer: the sentence of §0 gives the last day to whatever has no date, so `a2` falls due on day 10 and the result is a breach by Bob; a permission or a ban named as the remedy ends.
  What was ruled is that damages for an earlier failure are carried over "with their original deadline" (§1.2), and a remedy with no deadline has none to carry.
  What was ruled also says that a duty "that has no date, and was not done, is a breach" (§1.3, condition 2), which points to the other answer.
  Three language models, shown only the plain meanings of the words and the sentence of §0, each called the kept answer wrong, at 80 to 85%; the same three called the dated remedy, which is ruled, wrong at 55 to 60%, so their answer does not tell the two apart.
  Under `UNTIL` with no `EXPIRES` there is no last day to give, and the question is not asked there (6 cells keep such a remedy armed).

- **Q13. A remedy for an earlier failure that stands in a `RAND` which was lost before the last day, in an `ROR` that has a side left: is it kept after the end, or dropped with the `RAND`?** (§6.1; 1 cell)
  `(((PARTY Alice MUST a0 WITHIN 2 LEST (PARTY Bob MUST a1 WITHIN 9)) RAND (PARTY Carol MUST a2 WITHIN 3)) ROR (PARTY Alice MUST a3 WITHIN 8))` under `EXPIRES ON 4`, nobody doing anything, and the trace running to day 20.
  Today: `a0` fails on day 2 and arms its remedy `a1`, which is owed to day 11; `a2` fails on day 3, so the `RAND` is lost; `a1` is left `armed` in the log with no fate, and nobody is blamed for it.
  `a3` is dropped with a note, and the result is `FULFILLED`.
  With no ending at all the build does the same: after day 3 only `a3` is left of what remains, and the result is a breach of `a3` on day 8.
  One answer: the page on `RAND` and `ROR` (`consequences.md`) says that a lost `RAND` is dropped with what is open in it once an event later than its failure has passed, if the other side is still open, so the ending finds no remedy to keep.
  The other answer: §2 rule 4 keeps a remedy for an earlier failure, with its own deadline, so `a1` is kept to day 11 and, not done, is a breach by Bob.
  `a1` is not named in the note, which is the shape of #1490 (a duty due after the last day, in a `RAND` side that failed, left `armed`), so a repair of #1490 changes this cell's line whichever way Q13 is ruled.
  The same remedy in a `RAND` that has a member with no date, or a member that fails on the last day itself, is read as not in question: the ending falls at the instant of that failure, so no later event has passed and the rule of the page has dropped nothing yet, and §2 rule 4 gives the breach, which the build misses (legalese/l4-ide#1509).
  If "later" in the page does not mean that, the cell of #1509 in which the other member fails on the last day belongs under Q13 as well.

Known differences with issues of their own: a duty due after the last day, or a member, that a lost `RAND` or `EVERY` side leaves behind in an `ROR` that goes on, is left `armed` and no note names it (legalese/l4-ide#1490; 72 cells, in which that duty alone is left out of the answer and the rest is judged or pending); a member of an `EVERY` group dropped in a breach is not named in the note (legalese/l4-ide#1501; 16 cells, counted and not judged); an `ROR` that runs its sides one after the other (§8 item 5) still fails a duty with no date on the last day (legalese/l4-ide#1500; no cell in the table).
Q2 to Q6, #1490 and #1500 all turn on how an `ROR` reads its sides when time runs out, and a repair of #1481 that settled some of them case by case was tried and withdrawn (§6.4).

### 1.8 How an `or` ends: option B, built in two steps

**Ruled 29 December 2026; the equation (condition 5) and the note of a ban or a permission (the second half of condition 3) are ruled and not built.**

Meng ruled on 29 December 2026 (00:34:53Z), in chat: _"Yes to all ten"_.
The item he answered was about an `or` at the end of a term: his each-side rule, late fee included, built in two steps.
What he ruled is option B of the options put to him, with every condition below.
His rule, in his own earlier words of 29 December:

- A last day on the whole `or` is the same as that last day on each side: `D1 BEFORE t ROR D2` is equivalent to `(D1 BEFORE t) ROR (D2 BEFORE t)`.
- _"If an undeadlined ROR is a drafting error we should just call it out as such rather than trying to guess at how to repair it"_.
- Of an agreement's last day: _"An NDA is the clearest example of a two-phase agreement -- the main body plus surviving obligations. Aren't we conflating the two"_.

1. **Words.** A last day belongs to a term, the part under `EXPIRES`, never to "the agreement".
   What survives the term is written after it (`HENCE`) or beside it (`RAND`).
   The sentence of §0 (repeated in §6.1) and the three ruled lines of §1 that said "agreement" (the first line of §1.3, §1.3 condition 7 and §1.4 condition 1) say "term"; so do the lines of §2.1, §6.2 and §6.5 that spoke of the last day or the ending of "the agreement".
2. **The warning.** A side of an `ROR` dated after the last day, and a lone duty dated after it, are named at check as a warning, not a refusal, and the file goes on to run.
   The message gives both readings: a date inside the term, or a duty that survives the term and is written after it or beside it.
   It is silent where a notice, a count or a calendar date names the day, and where the part starts after the term starts; the page on errors says so.
   §1.3 condition 3 already rules "the note and the warning" for a duty due later; the build gave the note and not the warning.
   Whether to harden the warning into a refusal is a separate question, for after it has run on real files.
3. **The ban.** A ban that ends with the term is named at check as information (a ban on subletting should end with the lease; a duty of secrecy should not; L4 cannot tell), except the `SHANT … UNTIL` shorthand, which exists to end a ban, and a ban that stands again after the term.
   The note of the result names a ban or a permission that ended, as it names a duty (§1.3 condition 4 on its plain reading); `doc/reference/regulative/UNTIL.md` says the opposite and is corrected when the note is built.
4. **Return or destroy, and the other survivors.** The clause stands beside the term where the request that sets it off can come inside the term; after the term, in its `HENCE`, where the request can come only at or after the end, or the end itself sets it off.
   An "after" also needs something still pending in the term, or a fixed last day as well as the act, because when everything in the term was done before an act ended it, what follows does not start.
   A tail dated from the end (twelve months of non-solicitation, six years of secrecy) has a last day of its own.
   An `or` of undated duties inside the term is due on the last day, as today.
5. **The equation.** A last day on a whole `ROR` is the same last day on each side, and so is an act or a notice that ends the contract early: each side ends separately, and a late fee for a side that failed goes with the `ROR` once another side is let go.
   It applies at the fixed last day as well as to an early end.
   The ending's own `HENCE` goes once, not onto each side.
   The note says that the fee was dropped, and why.
   Where it reaches it answers Q10 and the shapes of Q5 that have a remedy, and it narrows §1.2 to the parts in which no side of an `ROR` is let go.
6. **Not ruled by this.** The other direction of the equation (a lapsed permission or ban does not fulfil an `ROR` while a kept remedy is pending, Q5 reading 1), so Q5 stayed open for what the equation does not reach; Q4; Q6.
   Answered since for a permission: it does fulfil the `ROR` (card OR3b, 2026-12-30, `NORM-LOG-SPEC.md` §6.1).

Built in two steps.
Step one, which is built, is the pull request that recorded this section: conditions 1 and 2, the check half of 3, and the teaching of 4 (the page for authors).
Step two is ruled and not built: condition 5, and the note half of 3.
Step one adds to what a check prints and changes no answer of a run; step two changes what the build answers.

## 2. What it means

Take a part `c`, which starts at some instant, one or more closing lines, and what follows.
A closing line names a party or `ANY PARTY`, an act as a pattern, and optionally a condition (`PROVIDED`) and a window (`AFTER`, `WITHIN`, `BEFORE`) that says when the power may be used, counted from the start of `c`.
Several closing lines ("either party may cancel") are joined with `OR` and share what follows.
Let `k` be the first event that matches a closing line; of two events with one date, the first is the one written first.

1. With no such event, the result is `c`'s.
2. An event takes effect in the order that #1395 gave: first, every deadline that the event shows to have passed lapses, earliest first; only then is the event looked at as an act.
   So before `k` ends anything, every deadline earlier than `k` has lapsed inside `c`.
   - If `c` has been fulfilled by then, the result is `FULFILLED`: the part ended by itself, and what follows does not run.
   - If `c` has been breached by then, the breach stands, `k` ends what is still open in `c` by rules 4 and 5, and what follows runs beside the breach, as the two sides of a `RAND` do.
   - Otherwise `k` ends `c` by rules 4 and 5.
3. `c` does not see `k`, and nor does what follows. A clause beside the part sees it as it sees every event.
4. Of what is pending in `c`, the remedies are kept: whatever is there because an earlier duty of `c` was not done or a ban of `c` was broken, with the deadline it had, even if that deadline is the day of `k`.
   (Narrowed by §1.8, condition 5, ruled on 29 December 2026 and not built: a remedy in one side of an `ROR` goes once another side is let go.)
   A remedy is what stands after the `LEST`, and all that it leads to, up to the point where the party in breach has done what it asks.
   From there on the contract goes on, and that is dropped like the rest, whether it had begun before `k` or not.
   - A right to claim leads to what it claims: the buyer who claims before cancelling and the one who claims after it are both paid.
   - A repair, once done, leads to nothing: "repair, and then the next delivery" does not revive the contract.
   - A remedy with an ending of its own ("repair it, until the buyer releases you") is kept with that ending.
     Where that ending is an act of `ANY PARTY`, it is asked of nobody, so it is not the party in breach doing what the remedy asks, whoever acts: what follows it is kept too. An act that the ending line gives to the party in breach is.
   - What follows a `MAY` that merely lapsed is no remedy (OWED, condition 4).
   - A failure from before `c` began does not count: a buyer who releases the repairer ends the repair, although the repair is there because of a failure.
5. Everything else is dropped. A deadline that falls on the instant of `k` has not passed, so that duty is dropped and not breached (CLOSING, condition 1).
6. What follows runs from the instant of `k`, beside what was kept.

Some consequences:

- **A breach is final.** Ending a contract never takes a breach back, so a rescission that treats the contract as never made is written as an ending followed by restitution, and an earlier breach still shows.
  CSL's condition that a breach at one time depends only on what happened up to that time (Definition 2.2.1) keeps this so.
- **The closing line is a power, not a permission.** It says that the act ends the part, not that the party was allowed to do it.
  Whether they were is a clause of its own beside the part, which sees the act and can find it a breach.
- **In an `ROR`, a side that failed earlier is not a breach.** "Deliver by 10, or refund by 60", cancelled on day 50, is `FULFILLED`: on day 50 nobody was in breach yet, because the refund was still open.

CSL has no operator for this: its lease example writes the notice into each month's renewal.

**Warned of** (decided by Claude 2026-12-27, pending Meng's review; legalese/l4-ide#1469): a `LEST` in a part that leads back to the rule it stands in, other than through the `HENCE` of a duty of the party who failed, starts a next round that rule 4 keeps (`lint/ending-keeps-the-next-round`).
Nothing is said where the ending is inside that rule, so that each round has an ending of its own, or of a `MAY`, whose `LEST` is no failure.
Which `HENCE` cures is read from how the parties are written, not from their values, and a party that is a name other than a constructor, such as a rule's input, is taken to be the one in breach.

**Assumed, not ruled:**

- What follows also runs when the part had been breached. Condition 2 of UNTIL makes no exception; the design it was drawn from did ("the verdict is that breach", and nothing follows).
- What follows does not run when the part had been fulfilled: there was nothing left to end.
  This can surprise. A merger agreement of which only the covenants are encoded is over when they are done, and a later termination leads to no fee. So a note has to say it: "all that this ending could end was done before it came".
- Damages due on the very day of the cancellation are kept.
- Where a remedy ends (rule 4). Otherwise a cure that leads back into the contract would revive it after it was cancelled.
  The cost: damages written as two instalments, the second in the `HENCE` of the first, lose the second. Written side by side, with a date each, both are kept.
- That a failure counts only if it was in the part that is ended, and that a remedy keeps an ending of its own.
- What a closing line may ask of the record (§5): a fact that another clause may record by acting on the same event is refused, which reads condition 4 of UNTIL narrowly.
- Where one act ends a part and a part inside it, only what follows the outer one runs. Nothing in the part sees the act (rule 3), so it does not end a remedy that names the same act as its own ending either.
  With one last day for both, the inner one ends first, and what follows it ends with the outer: a duty with no date never starts, but a breach or a record that stands there at once is made.
- In an `ROR` inside the part, where one side is damages for its own earlier failure and the other is still open, the open side is dropped and the damages are kept.
  (So the build. Ruled otherwise on 29 December 2026, and not built: the damages go with the `ROR`, §1.8, condition 5.)
- Kept damages always run on. OWED's conditions 2 and 5 leave open the word for them, and how a drafter lets them go on purpose.
  One of the four agreements of §7 wants it: it forgives an ordinary failure when it is terminated. It can be written today by putting the failure on the record and the damages in a clause beside the part. A word for it is noted here, and not designed.

### 2.1 Several endings of one part

The customer may terminate, and gets back what was prepaid; the provider may terminate, and is paid the balance.
Each ending line can have its own `HENCE`, and only that of the ending that comes runs:

```
UNTIL PARTY Customer DOES terminate HENCE `the refund`
UNTIL PARTY Provider DOES terminate HENCE `the balance`
  `the services`
```

- The lines stand in one column, with the part further right.
- What follows a line stands on that line; anything longer gets a name, or brackets.
- With one line, the `HENCE` may stand after the part, as in §0.
- `UNTIL` and `EXPIRES` lines may be mixed, as for a term that either party may end on 45 days' notice, and at once for insolvency.
- Of two acts on one date that each end the part, the one written first in the trace counts, whichever line it matches; where one act matches two lines, the upper line counts; a last day is over only after everything dated that day.

Assumed, not ruled.
Putting one ending round the other is no substitute: in the trial a customer who had ended the contract, and was owed the refund, was in breach for the balance when the provider "terminated" five days later.

## 3. Weak until, and only weak

Temporal logic has two untils.
_a until e_ in the **strong** form says that `a` holds up to `e` and that `e` does happen.
In the **weak** form it says that `a` holds up to `e`, or for ever if `e` never comes.

**L4's `UNTIL` is to be the weak one.**
For a single ban it is exactly that operator: `(PARTY p SHANT a) UNTIL e` is "not `a`, weak-until `e`".
For a larger part it is more than one operator of temporal logic: the part is judged up to the closing act, and what follows is judged after it.

**A strong form is not needed.**
It is the weak form and one thing more, "and `e` happens some day", and L4 can already say that as a duty beside the part.
With a date, `PARTY Tenant MUST vacate WITHIN 30`, it says more than a strong until, because it says who and by when.
Without a date it says just what the strong form says, and has the same weakness: an undated `MUST` is still open on day 1000, and nobody is ever in breach of it.
Two reasons against building the strong one in:

- **No breach could come of it.** No finite run of events breaks "some day", so there is no day on which it was broken and nobody to blame, and a breach in L4, as in CSL, has both.
- **It would ask for what the contract did not.** "The borrower must not sell the collateral until the loan is released" does not oblige the lender to release it.

**The weak form is what L4's bans already mean.**
A `SHANT` with no deadline is a ban for ever, which is the weak until whose closing act never comes; `SHANT … WITHIN n` is the weak until that ends when the clock has passed `n`.

**The rest of the family.**

- **Release** (`e` releases `a`, but the moment of `e` still counts) is, for a single ban, the other answer on card CLOSING. Case 13 shows how to write it.
- **CTL**, the logic of "on every path" and "on some path", asks questions about a contract and is not part of one.
  `l4 explore --always` and `--reachable` ask two of them; none of `explore`'s questions has an until in it today.
  One of them will have to guard this feature: with the weak form, a model from which the closing act is missing looks like a contract that nobody ever ended, so the explorer is to warn when a closing act can never happen (UNTIL, condition 5; not built).

## 4. The cases

A sale: the seller must deliver by day 10, and then the buyer must pay within 30 days; `main` breaches if the seller does not deliver, and in `sale` the seller then owes damages within 30 days.
The buyer may cancel.
"Today" is the exit written with `ROR` and a `MAY`, run; "wanted" is what §2 gives.
The build prints what the last column wants, in all thirteen, alone and as either side of a `RAND` and of an `ROR`.
Cases 1 to 12 are the before-and-after cases that UNTIL's condition 3 speaks of, and end with `WAITUNTIL 100`; 13 is new, and ends with `WAITUNTIL 200`.
In every case where something is dropped or kept, a note is to name it (OWED, condition 1).

|     | contract                                                            | what happens                               | today                                                                     | wanted                                                                                                                         |
| --- | ------------------------------------------------------------------- | ------------------------------------------ | ------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| 1   | `main`                                                              | cancelled on 5                             | `FULFILLED`                                                               | `FULFILLED`; the delivery was dropped                                                                                          |
| 2   | `main`                                                              | nothing                                    | only "Buyer MAY terminate" is printed                                     | breach by the seller, day 10                                                                                                   |
| 3   | `main`                                                              | delivered on 3, paid on 20                 | `FULFILLED`                                                               | `FULFILLED`                                                                                                                    |
| 4   | `main`                                                              | delivered on 3, cancelled on 15            | `FULFILLED`                                                               | `FULFILLED`, and a note that the price, due by 33, was dropped                                                                 |
| 5   | `main`                                                              | cancelled on 50                            | `FULFILLED`                                                               | breach by the seller, day 10                                                                                                   |
| 6   | `main`, the power limited to 10 days                                | nothing                                    | `FULFILLED`                                                               | breach by the seller, day 10                                                                                                   |
| 7   | `sale`                                                              | cancelled on 15                            | `FULFILLED`                                                               | the damages stay owed; unpaid, a breach by the seller, day 40                                                                  |
| 8   | `sale`                                                              | nothing                                    | only "Buyer MAY terminate" is printed                                     | breach by the seller, day 40                                                                                                   |
| 9   | `sale`, with confidentiality beside it                              | cancelled on 5, disclosed on 50            | breach by the seller, day 50                                              | the same                                                                                                                       |
| 10  | the same                                                            | cancelled on 5                             | the ban is still open                                                     | the same                                                                                                                       |
| 11  | the same, and materials to be returned within 30 days of cancelling | cancelled on 5                             | breach by the seller for the undelivered goods, day 40                    | breach by the seller for the materials, day 35                                                                                 |
| 12  | the same                                                            | cancelled on 5, delivered on 7, paid on 20 | the ban is still open, and the materials are forgotten                    | breach by the seller for the materials, day 35                                                                                 |
| 13  | a loan with a ban on selling the collateral                         | sold and repaid in one act                 | breach or `FULFILLED`, by whether the two are joined with `RAND` or `ROR` | by default no breach; written the other way, a breach by the borrower on that day, and after a plain repayment the ban is over |

**What follows a breach** is not in the thirteen, and the trial adds it: case 5 with `HENCE` the return of a deposit within 30 days, nothing returned.
Both failures come out, the undelivered goods on day 10 and the deposit on day 80.

**Compared with a second program.**
The rules of §2 and §6 were also written as a small reference model, and random contracts were run on both, up to three levels deep, with permissions, bans, notices that name their day, conditions, withdrawals and endings inside endings.
On the last build, 25,040 runs of contracts with `UNTIL` alone and 31,760 with `EXPIRES` gave no difference in outcome or date.
Each was also run with days on which nothing happens put in at random, and cut in two and gone on with, and again none differed.
Twelve models were made wrong on purpose, one for each rule that is easy to get wrong.
Eleven were caught, some of them only by contracts aimed at the shape in question; the twelfth, which forgets the ending that a kept remedy has of its own, is caught by a case written by hand.

**Case 13, the recipe.**
Meng asked that the other reading stay open to a drafter.
CLOSING's condition 3 names the way: a ban of its own beside the promise.
A plain one outlives the loan, which is the fault that #1201 reports, so it needs a closing line of its own, which passes over a repayment that is itself a sale:

```
`no sale of the collateral`
  MEANS PARTY Borrower SHANT act PROVIDED `sells the collateral` act
          UNTIL PARTY Borrower DOES act PROVIDED `repays` act AND NOT `sells the collateral` act
          LEST BREACH BY Borrower BECAUSE "sold the collateral"
```

- A sale is a breach by the borrower on that day, whether or not the same act repays.
- Any other repayment ends the ban.
- `` `sells the collateral` `` and `` `repays` `` are the drafter's own questions about an act, so the act has to say how the loan was repaid.
- Only the ban goes in it. What else is to end with the loan stays in a part that ends on any repayment.
- A duty to do the closing act, such as to give notice, is written beside the part for the same reason: inside an `UNTIL`, it would not see the act.

UNTIL's condition 7 asks for a warning when a ban stands inside a part whose own closing act it forbids.
Here the `PROVIDED` rules that out, and the warning has to read it or it will fire on its own cure.
The recipe runs.

## 5. The table in issue #1201

A loan (interest within 30 days, then repayment within 30 days) and a covenant (no leverage above 3).
With `UNTIL` the covenant is written once, with no `WITHIN`, beside the loan:

```
UNTIL PARTY Borrower DOES `repay the loan`
  `the covenant`
```

| contract today                  | events                                                         | today                 | wanted                                                                | with `UNTIL`                                                                                                    |
| ------------------------------- | -------------------------------------------------------------- | --------------------- | --------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| loan, covenant with no `WITHIN` | interest on 10, leverage 4 on 20                               | breach, day 20        | breach                                                                | breach, day 20                                                                                                  |
| the same                        | interest on 10, repaid on 35                                   | the ban is still open | fulfilled                                                             | `FULFILLED`                                                                                                     |
| the same                        | interest on 10, repaid on 35, leverage 4 on 50                 | breach, day 50        | fulfilled                                                             | `FULFILLED`                                                                                                     |
| loan, covenant `WITHIN 40`      | interest on 28, leverage 4 on 45, repaid on 50                 | `FULFILLED`           | breach                                                                | breach, day 45                                                                                                  |
| loan, covenant with no `WITHIN` | **repaid on 5, out of turn**, interest on 10, leverage 4 on 20 | breach, day 20        | breach: the loan passed the early repayment over and is still running | **no breach**, which is wrong, unless the closing line says more; the loan still waits for repayment, by day 40 |

The first four rows are the issue's own table; the last is the repayment out of turn that UNTIL's condition 8 asks about.
It is the difference between an act and a state of affairs.
The loan waits for interest first, so a repayment on day 5 is not the act it is waiting for, but it is the act that the closing line names.
The drafter can say so: the loan records that the interest was paid (`HENCE COMMIT`), and the closing line asks for it (`PROVIDED`).
A fact that is not on the record is simply not there, and the closing line does not match.
What is to be refused (UNTIL, condition 4) is a closing line whose answer turns on the order in which one event is handled: it asks for a fact that another clause may record by acting on that same event.
A fact recorded by a deadline that the event shows to have passed is there already (§2, rule 2), so "the buyer may cancel if the delivery was missed" can be asked, even when the cancellation is the first event.

**What `UNTIL` will not express:**

- **"For as long as the loan lasts."** It ends a part on an act, and not on the end of another obligation.
  A loan that ends in some other way, by a deadline that passes or by a breach, does not end the covenant, unless each of those is given an act of its own.
- **A state that no event reports.** A ratio that nobody reports is never checked.
  Duties that last while something is so are `LASTING-DUTIES-SPEC.md`.
- **An ending on a date.** That is §6.
- **Un-breaching.** See §2.
- **A pause.** Suspending a contract and resuming it stops every clock in it, and is not designed.

## 6. Ending on a day

### 6.1 The rule

> The last day is the deadline of whatever has none. When it is over, the term ends as if it were cancelled then.

One exception stands beside it: what follows from an earlier failure is kept, with its own deadline.
That exception has one of its own, ruled on 29 December 2026 and not built: in an `ROR`, it goes once another side is let go (§1.8, condition 5).
Whether a remedy with no deadline of its own is kept with no end, or falls due on the last day, is open (§1.7, Q12); today it is kept with no end.
Whether a failure on the last day itself counts as an earlier one is open (§1.7, Q1); today it does.

| what is pending on the last day                                        | `EXPIRES`                                          | an act on that day (`UNTIL`) |
| ---------------------------------------------------------------------- | -------------------------------------------------- | ---------------------------- |
| a duty due earlier, not done                                           | breach                                             | breach                       |
| a duty due that day, not done                                          | breach                                             | dropped                      |
| a duty with no date                                                    | breach on the last day                             | dropped                      |
| a duty due later                                                       | dropped, with a note                               | dropped, with a note         |
| what follows from an earlier failure: damages, a right to claim, a ban | kept, with its own deadline; with none, open (Q12) | kept                         |
| any other ban or permission, with a later date of its own or without   | ends                                               | ends                         |
| what has not been triggered                                            | never starts                                       | never starts                 |

All rows were run, and since 2026-12-28 each row is a test of the result, the fate of each duty and the note, for each way a part can end and each place a duty can stand in it: alone, each side of a `RAND`, each side of an `ROR` with the other side due before, on or after the day or not at all, in a remedy, after a failure, and as a ban or permission of its own (`jl4/tests-cli/fixtures/endings-by-place/`, 79 files; the act whose cause is absent is read alone only).
For the four endings that run to a last day (a fixed day, a notice, a count from a warning, an act after the day) the table adds the sides of a chain of three, and, as a side of an `ROR`, a `RAND`, an `EVERY` group, an `ROR`, an `UNTIL` or `EXPIRES`, a duty with a remedy, a ban or permission, and a duty that reads an input (a `RAND` under the fixed day only).
Each answer that is not open was worked out by a second program written from this document, before the build was looked at, and that program is not part of this change.
The eight cells of the `*-undated-remedy.l4` files were written by hand afterwards, when a review found their shape, and the five of `expires-remedy-in-rand-side.l4`, when a check on random contracts found the shape and a probe found its dated forms.
The test reads the result, the fate of each duty and the note; it does not read the day or the party of a breach.
In the 72 cells of #1490 the program's answer stands for every duty but the one that is left out.
Of the 1,103 cells, 793 are judged: 530 on the answer of that program, which the build gives, and 263 on the build's own answer, because §1.7 leaves the question open (the `OPEN Qn` cells).
254 cells are PENDING: in 252 the build's result is the one §6.1 gives and its norm log or its note is not; in the other 2 the result is not, and the line says what the build answers today (`build-result=`; on those cells the test reads only that result).
Of the 254, 241 are on #1481, 12 on #1490 (the note should name a duty that #1490 leaves `armed`), and 1 on #1509.
The test fails when one starts to agree, or when its result stops being what the line says, so that the mark goes in the change that mends the build.
In 149 of them the line cites Q4's reading of a side that is itself a compound; which of those would change with another ruling is open.
56 are counted and not judged (§1.7: Q5, 32 cells; Q6, 8 cells; legalese/l4-ide#1501, 16 cells).
A duty that a lost `RAND` or `EVERY` side leaves `armed` (legalese/l4-ide#1490) is left out of the answer of its cell, marked `NOT JUDGED`, and the rest of the cell is judged or pending.

- The whole last day counts. The ending comes after everything dated that day, and shows with the first later event.
- What follows, the `HENCE`, runs from the last day. That is so even when all in the part was done before it: a lease whose rents are paid still ends, and its deposit is still due.
  If nothing follows the last day, a part in which all is done is `FULFILLED` at once, and the day is not waited for.
- A duty with no date that arises only because the last day is over, such as what follows a ban that ran to that day, never starts. Nobody could have done it in time.
- A day fixed at the start that is over before the part begins ends it there: nothing in it is owed, nothing follows, and a note says so. A record that stands at the head of such a part is not written. A contract that expires on 31 December, and is to begin when a licence is granted, never begins if the licence comes in January.
- A duty with no date in an `ROR` is a breach only if no other side is left. "Hand back the keys, or pay by next month" is dropped, because on the last day paying was still open.
  The build does not follow it in 253 cells of the test described above, which are marked PENDING (legalese/l4-ide#1481; in 12 of them the cause is #1490).
  In 252 the result is the one the sentence gives, and in the other, the first cell of `expires-remedy-in-rand-side.l4`, it is not (the next bullet).
  In 241 the norm log is not: it lists a duty as failed (to breach) where the sentence says it is dropped, or leaves it `armed`; in 12 only the note "Ended unfinished" differs, because a duty that #1490 leaves `armed` is the one it should name.
  In 44 cells, those 12 among them, the note is not printed.
  Whether the sentence also drops the remedy of such a duty is open (§1.7, Q10).
  What the build does beside a side due on the last day, or beside another duty with no date, and beside a side that is itself a compound, is open (§1.7, Q2 to Q4).
- A remedy for an earlier failure is kept (§2 rule 4).
  The build loses a remedy that a member of a `RAND` owes when another member of the `RAND` has no date, or fails on the last day, in an `ROR` that has a side left: the remedy stays `armed` with no fate and no note, and the result is `FULFILLED` where the rule gives a breach by Bob (legalese/l4-ide#1509; 2 cells of `expires-remedy-in-rand-side.l4`, marked PENDING with the result the build gives today).
  (By §1.8, condition 5, ruled on 29 December 2026, `FULFILLED` is the right result there, since the side that is left is let go on the last day; what is still wrong is that no note names the remedy.)
  Where the other member failed before the last day, the build drops the remedy with the lost `RAND`, as the page on `RAND` and `ROR` says; whether §2 rule 4 keeps it instead is open (§1.7, Q13).

**Why a duty due later is dropped.** Two agreements, each right under one rule and wrong under the other:

|                  | goods delivered on 20 December, the price due in January | a lease of twelve months that says "every month", all twelve rents paid |
| ---------------- | -------------------------------------------------------- | ----------------------------------------------------------------------- |
| the last day     | 31 December                                              | the last day of month 12                                                |
| pending that day | the price                                                | the rent for month 13, due the next day                                 |
| keeping it       | right                                                    | wrong: a tenant who paid everything is in breach                        |
| dropping it      | wrong, unless the price is written beside the part       | right                                                                   |

L4 cannot tell the two apart: both duties stand after a `HENCE`.
A dropped price is announced by the note and by a warning when the file is checked (`lint/ending-drops-a-duty`), and can be written beside the part.
With a notice nobody can say beforehand which month is the last, so the other mistake could not be written around.

Against the rule: the American sales statute keeps "any right based on prior breach or performance" when a contract is terminated ([UCC § 2-106(3)](https://www.law.cornell.edu/ucc/2/2-106)). L4 keeps the first kind and drops the second.
So the warning has to name the duty and show the clause to write beside the part.

### 6.2 Notice

A term that ends "on 45 days' notice" goes on for 45 days with all its deadlines, and then ends on a day, with no act on that day.
The notice names the last day, and the 45 days are a test of whether it is good.

```
`the agreement` MEANS
  EXPIRES ON end
    WHEN PARTY Recipient DOES `give notice` end PROVIDED `gives 45 days` end (THE TIME OF THE ACTION)
    UNLESS PARTY Recipient DOES `withdraw the notice` end WITHIN 5
      `the services from month` 1 RAND `the notice clause`
  HENCE PARTY Recipient MUST `pay the termination charges` WITHIN 30

`the notice clause` MEANS
  PARTY Recipient MAY `give notice` end PROVIDED `gives 45 days` end (THE TIME OF THE ACTION)
    HENCE `the handover plan` end RAND `the notice clause`

`the handover plan` MEANS                 -- GIVEN end IS A NUMBER
  UNTIL PARTY Recipient DOES `withdraw the notice` end WITHIN 5
    PARTY Provider MUST `send a handover plan` WITHIN 10
```

- The notice clause stands under the heading, so that it ends with the rest. Beside the part it would go on for ever, and a notice given after the end would still ask for a handover plan.
  It also keeps the part open: while a notice can still be given, not everything has been done.
- The test is written once, under a name, and used in both places.
- `EXPIRES ON` takes any expression: `EXPIRES ON (THE JOIN PLUS 45)` for a notice that names no day.
- The time for withdrawing can count from another act than the notice, such as the other party's answer: that act is put on the record, and the line asks for it.

### 6.3 The rules

Assumed, not ruled, where no ruling is named.

1. A notice fixes the last day, and the whole of that day counts. (Ruled, §1.6.)
2. Until the last day is over, everything under the heading goes on as before, including what starts after the notice.
3. When it is over, §6.1 applies, and a note names what ended unfinished.
4. A notice that does not meet its condition, or names a day already past, ends nothing, and a note says so.
5. If several notices stand, the earliest last day counts; for the same day, the notice given first. A notice with a later day does not put the end off.
6. A notice can be withdrawn only if the contract says so, in the time it allows, and not after the last day. A withdrawal that names the last day takes back the notices for that day that are still in time. The part goes on as if they had not been given; a breach already committed stands.
7. A withdrawal that comes too late, or names a day that no notice named, does nothing. For the one that comes too late, a note says so; the other is an act that nothing in the contract waits for, and is passed over like any such act.
8. If an ending in the same heading, or in one round it, comes before the last day, the part ends then, and only what follows that ending runs. If a part inside is ended first, the last day still comes, and what follows it runs too.
9. What stands under the heading ends, and what stands beside it goes on.
10. The part sees the notice, as it sees every event: the notice ends nothing by itself. (An act that ends a part at once is not seen by it: §2, rule 3.)
11. A notice given when everything in the part has been done ends nothing, and a note says so, unless an earlier notice still stands and something follows its last day: that day keeps the part open, so the new notice counts by rule 5 (open, §1.7, Q7).

One picture gives nearly all of them: each good notice starts a count of its own, side by side with the others, and the part is not touched until one of them has passed its last day. A withdrawal takes away the counts it names.
So a withdrawal has nothing to restore.

### 6.4 Tried

The agreement of §6.2: months of service are due on days 30, 60, 90 and so on, the notice of day 40 names day 90, and the handover plan is sent and the charges are paid, unless the row says otherwise.

| what happens                                                              | answer                           |
| ------------------------------------------------------------------------- | -------------------------------- |
| all as it should be                                                       | `FULFILLED`; month 4 is dropped  |
| the charges not paid                                                      | breach by the recipient, day 120 |
| nothing served after month 1                                              | breach, day 60                   |
| month 3 not served                                                        | breach, day 90                   |
| no notice, month 3 not served                                             | breach, day 90                   |
| a notice of 20 days                                                       | ends nothing, with a note        |
| a second notice for day 88; for day 120                                   | ends after 88; ends after 90     |
| withdrawn on 44; on 46, too late                                          | goes on; ends after 90           |
| withdrawn on 44, a new notice on 50 for day 120                           | ends after 120                   |
| two notices, for 90 and 120; the later one withdrawn; the first withdrawn | ends after 90; after 120         |
| the handover plan not sent                                                | breach by the provider, day 50   |
| the handover plan still open when the notice is withdrawn on 44           | dropped, with a note             |
| a further notice on day 100, after the end                                | nothing                          |

Two variants were run without the notice clause.
Where the contract sets no limit on withdrawing, a withdrawal on the last day itself is good, and one on the day after is not.
Where the five days count from the provider's answer, given on day 48, a withdrawal on 53 is good, and one on 54 is not.

A repair of the log for the `ROR` bullet of §6.1 was written on 2026-12-28 and withdrawn the same day.
Each side of an `ROR` was told, before any side was told, whether another side was open after the last day, and a side was read by what is in it.
It mended 237 of the 255 cells then marked PENDING, and the only other cells it changed were the 8 of Q10, to the other answer.
Reviews then found results that it changed against this section, in shapes the table did not hold: a breach by an `ROR` beside an `EVERY` group with its own deadline on the last day became `FULFILLED`, because the group was read by its members' deadlines; and so did a breach beside an inner ending on the last day whose `HENCE` fails that day, while the build's own log recorded the breach.
They found also that a duty with no date in a lost `RAND` side, which the log used to call failed, was left `armed`.
Q2 to Q6, #1490 and #1500 all turn on how an `ROR` reads its sides when time runs out, and a repair that settles some of them case by case is not proposed here.
The code is not merged, and is not part of this change.

### 6.5 An ending inside a part that is ended

Ruled on 26 December 2026 (§1.6).

A lease inside a larger agreement ends on day 90, and the deposit is due by 120. The term of the larger agreement ends on day 100.
By §2 the deposit is dropped, and a note names it.
The other answer, that what follows an ending goes on whatever ends round it, was built and tried too, and does harm: what stands after an ending is sometimes the after-care of what ended, and sometimes the next stage of the same thing, such as a renewed lease.
With it, the library rule for lasting duties gave a wrong answer in 72 of 500 random histories, and with the present rule in none.

So the deposit is written beside the term of the larger agreement, and the checker says so (`lint/ending-drops-what-follows`) where an ending with a `HENCE` stands inside a part that can itself be ended:

```
(UNTIL PARTY Landlord DOES `everything ends`
   `the lease and the rest`)
RAND (EXPIRES ON 90
        FULFILLED
      HENCE `the deposit`)
```

### 6.6 What it does not do

- **A ban that by its own terms runs past the end** ends with the part. "Secret for three years from each disclosure" has to stand beside the part, as OWED's condition 3 says of any promise meant to outlive the contract. Two of the four agreements of §7 have such words.
- **A duty with no date that only arises when the service is over** ("delete the data as soon as the services have been completed") is due on the last day if it stands in the part and the last act of service is done that day. It belongs after the ending.
- **A repeating duty with no date** ("deliver the next batch") is a breach on the last day. Giving it a date mends that.
  The checker says of the `LEST` of a duty with no date that it can never be reached; under `EXPIRES` it can, and there the checker does not say it.
- **A notice that puts the end off** is not designed. One of the four agreements allows an extension; it can wait.
- **Dates and months** work where the trace starts on a date (EXPIRES, condition 6).
  The service's ledger counts seconds since 1970, a number larger than that of any date, and a last day given as a DATE is refused on such a clock, in the heading or in a notice.

## 7. Real agreements

OWED's condition 6 asked for two or three; four were tried, cut down to what their endings do: a transition services agreement, two agreements for cloud services, and a merger agreement, all filed with the American Securities and Exchange Commission.

| clause that outlives the ending                                                                      | by default                        | how it is written                                                                                      |
| ---------------------------------------------------------------------------------------------------- | --------------------------------- | ------------------------------------------------------------------------------------------------------ |
| fees for months already served (three of the four)                                                   | dropped, with a note              | the fees are a clause beside the part, which sees each month served                                    |
| termination charges                                                                                  | run                               | what follows the ending                                                                                |
| secrecy for six years after the end                                                                  | the ban ends                      | the ban has the same ending line, and what follows is the ban again for six years                      |
| a refund, or the balance of all fees, by who ended it                                                | each has to follow its own ending | a `HENCE` on each ending line (§2.1); the amount can use the day of the ending                         |
| a termination fee by the ground, one of them due only if a rival deal is signed within twelve months | run                               | what follows asks which act it was                                                                     |
| no liability for an ordinary failure, but for a knowing and intentional one                          | **damages are kept**              | the failure goes on the record, and the damages are a clause beside the part with an ending of its own |
| services for a time after the termination, for cash                                                  | run                               | what follows; the last month is announced, as in §6.2                                                  |

All of them were run on the trial but the refund and the balance, each written in its place.
Three of the four keep fees that the default drops, so the warning at check (OWED, condition 2) belonged to the first build and not to a later one.

## 8. What is built, and what is open

Built: the language, with each ending line's own `HENCE` and `EXPIRES AFTER`; the run; the checker's warnings; the state graph; the document; `l4 lts`; the service's answers; the documentation page.

- **How an `or` ends (§1.8), step one.**
  It is built, at `unstable` 3e958e4345.
  The words: a last day belongs to a term, in §0, §1 and §6 and on the page for authors.
  The warning at check for a duty dated after the last day (`lint/duty-after-the-last-day`), which names both readings and is silent where a notice, a count or a calendar date names the day, and where the part starts after the term starts.
  It reads `WITHIN`, and `AFTER` with `WITHIN` as their sum, for a duty on its own, a member of a `RAND`, a side of an `ROR` (each duty of a side that is several), a branch of an `IF`, an arm of a `CONSIDER`, the body of a `WHERE` or a `LET`, a rule called with its inputs named, what follows a `RECORD` with a `HENCE`, and a duty of `EVERY` with no `ONCE` or `UPON EACH` line, to any depth inside the term, and a time or a last day that is the name of a rule with no inputs that is a plain number; a bare `AFTER` that opens after the last day is not read, which is issue #1537, and nor is a duty handed to a rule as an input.
  It counts from the start of the trace, so a term that starts later can have a late duty that it does not name; it is never said wrongly for that reason.
  The information at check for a ban that ends with the term (`lint/ban-ends-with-the-term`), which is not given for the `SHANT … UNTIL` shorthand or for a ban that stands again after the term.
  The teaching of what stands beside the term and what after it, with one worked NDA, on the page for authors.

- **How the run is held to the rules.** A second program, written from §2 and §6 and knowing nothing of the evaluator, makes random contracts and says what each comes to.
  On the final build it was asked about 11,040 random runs, in one call, in one call with each day passing on its own, and cut into two calls.
  One answer differs, and it is the case of item 5 below.
  Twelve copies of that program, each with one rule wrong, all disagree with the build.
  The contracts include groups with a deadline of their own, and an `ROR` whose sides run one after the other because one of them could read an input that nobody supplied.
  A selection of the contracts is `jl4-core/test/golden/endings-cases.l4`, picked so that each of the twelve gets at least four of them wrong; `EndingsSpec` runs it.
- **What a note says.** Which duties ended unfinished and which are kept, by whom and by when, with values and not the names of variables; what would have come next after a kept remedy, or after an ending inside a part that was ended first; that all was done before the ending came; that a withdrawal came too late; that a notice ends nothing.
- **What the norm log says of an ending** (`NORM-LOG-SPEC.md`; assumed, not ruled, 2026-12-27).
  What waits in the part and is not kept gets a fate of its own, `dropped`.
  No word of a read sees that state, and it repairs nothing.
  What is kept goes on as the norm it was.
  An ending line is a power and no norm (§2), so it has no entry.
  Ending lines look at an act before the part does, and after the deadlines that the event shows have passed, so a read in one of them about the part has one answer, and is not refused as a read beside a sibling's entry would be.
  One entry can come late: an `RAND` says that it breached only when its other side is done, and `OUTSTANDING`, `UNCURED` and `REPAIRED` look at that.
  That is let through where the breach is the breach of the whole part, since the breach stands whatever the ending line answers, and is refused under an `ROR`.
  For the same reason a line can ask although the breach of the `UNTIL`, or of what is round it, is written only after the act.
  Two rare cases are left.
  After such a breach, `OUTSTANDING` in an ending line says yes of the other duty, which nobody needs to do any more: the breach stands, but a later failure of that duty is missing from the list of what was breached.
  It says yes too when the breach came from what stands round the `UNTIL`.
  In `(PARTY P MUST see WITHIN 20) RAND (UNTIL PARTY Q DOES stop PROVIDED OUTSTANDING (PARTY P MUST go) …)`, with `see` missed on day 20 and `go` due on day 30, Q can stop on day 25, and what follows the ending starts.
  By N13 the answer would be no, since nothing in a breached whole is outstanding.
  And those three words, asked of a duty in an `EVERY … ONCE ALL HAVE` without a `LEST`, are still refused by name when one member's own deadline has passed and another's has not.
  It is refused where a side of the part has not been run (item 5 below).
- **An `ROR` with a side that refuses** holds the refusal (card S1 in `NORM-LOG-SPEC.md`), so the order of §2 holds inside it.
  A refusal in a part, outside an `ROR`, is the answer of the whole.

Open:

1. `l4 explore` does not follow a contract with a part that can be ended, and says so: from the start it exits 1, and where an act leads to such a part it names the act as untried.
   Two states can read the same and still differ in what an ending would keep, so the explorer's notion of a state has to be widened first.
2. `l4 export bpmn` refuses such a contract by name. The other exports that carry no contracts refuse it as they refuse any other.
3. The word for what is kept (OWED, condition 5), and the words `WHEN` and `UNLESS` in the heading.
4. A notice that puts the end off (§6.6).
5. An `ROR` runs its sides one after the other when one of them could read an input that nobody supplied.
   Then L4 looks at the second side only when the first is over.
   If the second side was done before a notice came, and the first was still open, the part was over and the notice should end nothing (§1.7); the run counts the notice, and a note says that it may be wrong.
   Supplying the input mends it.
6. How an `or` ends, step two (§1.8; ruled 29 December 2026, not built): the equation, and the note that names a ban or a permission that ended.
   Until it is built the answers of §1.7 Q5 and Q10 stay as the table of §6.1 has them, and `doc/reference/regulative/UNTIL.md` still says that a permission or a ban that is dropped is not named.
7. Whether to harden the warning of §1.8 condition 2 into a refusal: a separate question, for after the warning has run on real files.
