# Ending a running part of a contract: `UNTIL`

**Status: ruled, not built.**
Four rulings of 26 December 2026 fix what it is to mean (§1).
Where the line is written is open (card WHERE), and a trial build comes before anything lands.
`UNTIL` is not a word of the language today: writing it is an error.
The "today" results in §4 and §5 were run on 26 December 2026 with `l4` built from `unstable` at `9cae13652` with #1395 merged into it; #1395 landed the same day as `3ace4c6e3`.
Everything about `UNTIL` itself is a design, and the results given for it are what the rulings say should come out, not what a program printed.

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
The nearest thing that can be written today is "the sale, or else the buyer may cancel", `` `the sale` ROR (PARTY Buyer MAY terminate) ``, and L4 answers `FULFILLED`: `ROR` offers the cancellation as another way of performing, so the missed delivery is forgotten.

`UNTIL` is to end a running part of a contract at an act, and to keep what had already gone wrong in it:

```
`the sale` UNTIL PARTY Buyer DOES terminate
           HENCE PARTY Seller MUST `return the deposit` WITHIN 30
```

- The part runs as it would alone, up to the first act that matches the closing line.
- A breach dated before that act stands.
- What is still pending in the part is dropped, except damages already owed for an earlier failure.
- What follows, the `HENCE`, runs from the closing act, also when the part had already been breached, but not when it had already been fulfilled.
- A clause that is meant to outlive the contract is written beside the part, joined with `RAND`, and is not touched.
- If the closing act never happens, the part is judged as if the line were not there.

The spelling above is one of the forms the trial is to use, and not a decision.

## 1. The rulings

All four are Meng's marks of 26 December 2026 on the "Open Rulings" bench (claude.ai artifact `H5KduqPLFBoPaZtsB8pQGc`, collection `gm-openrulings-1226`), read from the store.
The conditions are the cards' own words, except that "you" is written "Meng"; the notes are Meng's, word for word.

### 1.1 UNTIL: accept, option A

One new word, `UNTIL`, for any part of a contract, and not a line on a single `SHANT` or `MAY`.
Note: _"Does this give us parity with the equivalent operator from LTL/CTL or do we need strong and weak forms of until?"_ (§3 answers it.)

1. Nothing that can be written today changes its meaning. A prohibition with no deadline still never ends on its own.
2. Only the future is cut off. A breach dated before the closing act stands. What is still pending inside the part is dropped, except as card OWED says. What follows runs from the closing act.
3. The first step is a trial build that runs the twelve before-and-after cases of the design, with the part on its own and beside other duties, against today's rules for ROR. If it needs RAND or ROR to behave differently, this comes back to Meng.
4. If a closing line depends on a fact that may not have been recorded yet, L4 refuses to run rather than guess.
5. The explorer, the diagrams, the ledger and the service all show the closing line, in the same piece of work. The explorer warns when a closing act can never happen.
6. A deadline on a closing line limits when the power may be used and does not end the part. The checker says so wherever one is written.
7. The checker warns in two places. When a contract is ended by ROR and a bare MAY, it names UNTIL. When a ban stands inside a part whose own closing act it forbids, it says so. And `a RAND b UNTIL e`, with nothing to show what it covers, is refused, unless card WHERE leads elsewhere.
8. New: the specification says how each row of the table in #1201 comes out, and a repayment made out of turn, and names what A cannot express.
9. The ruling gets its own specification, and the documentation page ships with the feature and quotes a real encoding.
10. An accept binds the meaning, not the spelling. Where the words go is card WHERE; ending on a date is card EXPIRES.

### 1.2 OWED: accept, option A

When a contract is cancelled, damages for an earlier failure are carried over with their original deadline; a price or other follow-on duty is not.
No note.

1. When a cancellation happens, a note names each duty that was kept and each that was dropped, who owed it and by when. The documentation shows how a repayment ends a duty to put something right.
2. Where a cancellation could drop a payment, the checker says so when the file is checked, so that the drafter can keep it or let it go on purpose.
3. A promise meant to outlive the contract is written beside the part that can be cancelled, gathered under one name. There is no "cancel everything except these" form.
4. What follows a MAY that merely lapsed is not damages.
5. The keyword for what is carried says what it keeps. THE ACCRUED would fit B, not A; under A we choose a plainer word and show Meng.
6. The clauses that survive in two or three real contracts are tried first. One that fits none of this comes back to Meng.

### 1.3 EXPIRES: accept, option B

A whole agreement can end on a date or after a length of time, spelled `EXPIRES ON` a date and `EXPIRES AFTER` a length of time.
Note: _"Ok but seems a bit hard to teach given the long list of rules explaining its behaviour. And how is this different from using the keyword UNTIL in place of the EXPIRES?"_ (§6.)

1. The last day is inside: an act on 31 December counts.
2. A duty that was due by then, or that has no date, and was not done, is a breach.
3. A duty already triggered but due later stays owed, with its own deadline. So do damages for an earlier failure.
4. Bans, permissions and anything not yet triggered end. A note names what ended unfinished.
5. This differs from a cancellation on the same day (card CLOSING, condition 1). Running out lets the whole last day pass; a cancellation comes while there was still time.
6. Dates and "2 years" work where the trace starts on a date, and are refused with a reason where it does not. The service refuses an end date until it is decided what a contract's day means there.
7. An agreement may both expire and be cancelled; whichever comes first ends it.

### 1.4 CLOSING: accept, option A

An act that both breaks a promise and ends it is not a breach: the act that ends the promise is not judged by it.
Note: _"This is an acceptable default but let’s not foreclose the other design — if the drafter intends a B interpretation can we still give a cookbook way of doing it?"_ (Case 13 in §4 is that recipe.)

1. Under A and under B: a duty whose last day is the day of the cancellation is dropped, not breached. A cancellation one day later leaves the breach standing. This differs from an agreement that runs out (card EXPIRES), which lets the whole last day pass.
2. L4 prints a note when an act ends a promise that would also have forbidden it: "discharged by the act it forbids".
3. The documentation shows how to keep the claim: a separate ban beside the promise. It also says that a right that arises on lateness opens the day after the deadline, and that B was considered.

### 1.5 WHERE: no option marked; "let's do a trial"

Where the line is written stays open until Meng has seen the trial.
Note: _"Ok let’s do a trial!"_
Written before opening the recommendation: _"What happens if we syntactically put the UNTIL as a keyword alongside the rest of the deontic? So PARTY MUST PROVIDED UNTIL HENCE LEST."_

So the trial is to write one whole contract in three forms:

- after a part that has a name;
- as a heading, with the part indented under it;
- after a part in brackets.

The fourth form, a line inside one duty, is the one Meng asks about.
It can end only that duty, so the trial shows what is left of the same contract when it is written that way, and writes the clauses that it does fit.
It would be another spelling of the same meaning, which UNTIL's condition 10 leaves open, and not option B of that card.
After such a line, a `HENCE`, a `LEST` or a `WITHIN` could belong to the duty or to the ending, and Meng's order has a `HENCE` and a `LEST` after it.
The trial builds only a narrow version, which does not try that: the line is allowed on a duty that has no `HENCE` and no `LEST`, nothing may follow it, and anything else is refused with a plain message.

## 2. What it is to mean

Take a part `c`, which starts at some instant, one or more closing lines, and what follows.
A closing line names a party, an act as a pattern, and optionally a condition (`PROVIDED`) and a window (`AFTER`, `WITHIN`, `BEFORE`) that says when the power may be used, counted from the start of `c`.
Several closing lines ("either party may cancel") are joined with `OR` and share what follows.
Let `k` be the first event that matches a closing line; of two events with one date, the first is the one written first.

1. With no such event, the result is `c`'s.
2. An event takes effect in the order that #1395 gave: first, every deadline that the event shows to have passed lapses, earliest first; only then is the event looked at as an act.
   So before `k` ends anything, every deadline earlier than `k` has lapsed inside `c`.
   - If `c` has been fulfilled by then, the result is `FULFILLED`: the part ended by itself, and what follows does not run.
   - If `c` has been breached by then, the breach stands, `k` ends what is still open in `c` by rules 4 and 5, and what follows runs beside the breach, as the two sides of a `RAND` do.
   - Otherwise `k` ends `c` by rules 4 and 5.
3. `c` does not see `k`, and nor does what follows. A clause beside the part sees it as it sees every event.
4. Of what is pending in `c`, whatever is there because an earlier duty was not done or a ban was broken is kept, whoever failed and whoever owes it, with the deadline it had and its own `LEST`, even if that deadline is the day of `k`.
   What follows a `MAY` that lapsed is not kept (OWED, condition 4).
   When a kept duty is performed, that is the end of it: its own `HENCE` belonged to the contract that is over.
5. Everything else is dropped. A deadline that falls on the instant of `k` has not passed, so that duty is dropped and not breached (CLOSING, condition 1).
6. What follows runs from the instant of `k`, beside what was kept.

Some consequences:

- **A breach is final.** Ending a contract never takes a breach back, so a rescission that treats the contract as never made is written as an ending followed by restitution, and an earlier breach still shows.
  CSL's condition that a breach at one time depends only on what happened up to that time (Definition 2.2.1) keeps this so.
- **The closing line is a power, not a permission.** It says that the act ends the part, not that the party was allowed to do it.
  Whether they were is a clause of its own beside the part, which sees the act and can find it a breach.
- **In an `ROR`, a side that failed earlier is not a breach.** "Deliver by 10, or refund by 60", cancelled on day 50, is `FULFILLED`: on day 50 nobody was in breach yet, because the refund was still open.

CSL has no operator for this: its lease example writes the notice into each month's renewal.

**Taken for the trial, and not ruled:**

- What follows also runs when the part had been breached. Condition 2 of UNTIL makes no exception; the design it was drawn from did ("the verdict is that breach", and nothing follows).
- What follows does not run when the part had been fulfilled: there was nothing left to end.
- Damages due on the very day of the cancellation are kept.
- A right to claim that a failure gave (`LEST PARTY Buyer MAY claim …`) is kept as damages are.
- A kept duty's own `HENCE` is dropped. Otherwise a cure that leads back into the contract would revive it after it was cancelled.
  The cost: damages written as two instalments, the second in the `HENCE` of the first, lose the second. Written side by side, with a date each, both are kept.
- What a closing line may ask of the record (§5): a fact that another clause may record by acting on the same event is refused, which reads condition 4 of UNTIL narrowly.
- Where one act ends a part and a part inside it, the outer one ends.
- In an `ROR` inside the part, where one side is damages for its own earlier failure and the other is still open, the open side is dropped and the damages are kept.
- Kept damages always run on. OWED's conditions 2 and 5 leave open the word for them, and how a drafter lets them go on purpose.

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
  One of them will have to guard this feature: with the weak form, a model from which the closing act is missing looks like a contract that nobody ever ended, so the explorer is to warn when a closing act can never happen (UNTIL, condition 5).

## 4. The cases

A sale: the seller must deliver by day 10, and then the buyer must pay within 30 days; `main` breaches if the seller does not deliver, and in `sale` the seller then owes damages within 30 days.
The buyer may cancel.
"Today" is the exit written with `ROR` and a `MAY`, run; "wanted" is what §2 gives.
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

Each is to be run alone, and as either side of a `RAND` and of an `ROR`.

**What follows a breach** is not in the thirteen, and the trial adds it: case 5 with `HENCE` the return of a deposit within 30 days, nothing returned.
Wanted: both failures, the undelivered goods on day 10 and the deposit on day 80.

**Case 13, the recipe.**
Meng asked that the other reading stay open to a drafter.
CLOSING's condition 3 names the way: a ban of its own beside the promise.
A plain one outlives the loan, which is the fault that #1201 reports, so it needs a closing line of its own, which passes over a repayment that is itself a sale:

```
`no sale of the collateral`
  MEANS (PARTY Borrower SHANT act PROVIDED `sells the collateral` act
           LEST BREACH BY Borrower BECAUSE "sold the collateral")
        UNTIL PARTY Borrower DOES act PROVIDED `repays` act AND NOT `sells the collateral` act
```

- A sale is a breach by the borrower on that day, whether or not the same act repays.
- Any other repayment ends the ban.
- `` `sells the collateral` `` and `` `repays` `` are the drafter's own questions about an act, so the act has to say how the loan was repaid.
- Only the ban goes in it. What else is to end with the loan stays in a part that ends on any repayment.
- A duty to do the closing act, such as to give notice, is written beside the part for the same reason: inside, it would not see the act.

UNTIL's condition 7 asks for a warning when a ban stands inside a part whose own closing act it forbids.
Here the `PROVIDED` rules that out, and the warning has to read it or it will fire on its own cure.
All this is to be confirmed by the trial, and then goes on the documentation page.

## 5. The table in issue #1201

A loan (interest within 30 days, then repayment within 30 days) and a covenant (no leverage above 3).
With `UNTIL` the covenant is written once, with no `WITHIN`, as `` `the covenant` UNTIL PARTY Borrower DOES `repay the loan` ``, beside the loan.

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
  Duties that last while something is so are card LASTING on the same bench, and are not part of this.
- **An ending on a date.** That is §6.
- **Un-breaching.** See §2.
- **A pause.** Suspending a contract and resuming it stops every clock in it, and is not designed.

## 6. Ending on a date

Ruled (§1.3), with a question from Meng: how is `EXPIRES` different from `UNTIL`, and can it be taught?
It is held until that has been looked at (not ruled: a choice about the order of work).

What the two rulings make different is the fate of a duty that somebody already owes and that is not yet late:

| what is pending at the end                             | cancelled (`UNTIL`) | run out (`EXPIRES`)                                                                |
| ------------------------------------------------------ | ------------------- | ---------------------------------------------------------------------------------- |
| a duty whose last day has passed                       | breach              | breach                                                                             |
| a duty whose last day is that day                      | dropped             | breach, if not done by the end of the day                                          |
| a duty already owed and due later                      | dropped             | stays owed                                                                         |
| a duty already owed, with no date                      | dropped             | breach on the last day                                                             |
| damages for an earlier failure, due that day           | stay owed           | breach, if not paid by the end of the day                                          |
| damages for an earlier failure, due later              | stay owed           | stay owed                                                                          |
| damages with no date                                   | stay owed           | not decided: condition 2 makes an undated duty a breach, condition 3 keeps damages |
| bans, permissions, and whatever has not been triggered | end at the act      | end after the last day                                                             |

## 7. Order of work

1. This page.
2. The trial build, not to be merged: the thirteen cases and the deposit after a breach (§4), alone and beside other duties, on the order of events that #1395 gave; and one whole contract with a cancellation clause in the forms of §1.5.
   It stops, and goes back to Meng, if `RAND` or `ROR` would have to behave differently.
3. The surviving clauses of two or three real contracts (OWED, condition 6).
4. The form of the line (card WHERE), the word for what is kept (OWED, condition 5), and an answer on §6.
5. The build: the language, the checker's warnings, the explorer, the diagrams, the ledger, the service and the documentation page together (UNTIL, conditions 5 and 9).

One limit is known beforehand.
An `ROR` with a side that can refuse, or that reads an unknown input, is still run one side after the other (`doc/reference/regulative/consequences.md`), so the order of §2 does not hold inside it until a refusal can be held (card S1 in `NORM-LOG-SPEC.md`).
