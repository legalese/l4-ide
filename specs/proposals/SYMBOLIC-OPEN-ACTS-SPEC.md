# Symbolic open acts: `l4 explore` splits a number where the contract splits it

**Status:** Proposal, 2026-12-29. Nothing here is built. R-OA1 to R-OA3 (§9) were ruled by Meng on 2026-12-29, all three as recommended; the rest is assumed, not ruled. A review the same day added three things, also assumed, not ruled: lines that close a part of a contract (§3), the cost (§4.1), and what must land first (§6.1). A later change the same day, also assumed, not ruled, added the check of each class against its own number (§4) and the twin with two numbers of each class (§7). The amendment to R-L4 is recorded in [REGULATIVE-LOWERING-SPEC.md](REGULATIVE-LOWERING-SPEC.md) §9.
**Author:** drafted by Claude for Meng Wong.
**Scope:** acts whose open number is read only while the act is being taken (Stage 1). A number that lives on in the contract is registered as deferred (D-L11), not designed.
**Measured on:** an `l4` built from `unstable` at `7564896ce`, with z3 4.15.4; the table of §2 and the split of §6.1 on `unstable` at `e82897a4c` with the mend of legalese/l4-ide#1503. Line numbers are `unstable` at `d477316e9`.
**Order:** build after `main` is merged into `unstable`, because the prover's lowering has changed on both sides (§6), and after the explorer's known silent faults are mended or named on the coverage line (§6.1).

## 1. The gap

`PARTY Tenant MUST pay amount PROVIDED amount AT LEAST 1000` names one act for every number.
`l4 explore` refuses it (R-L4), so everything after the payment is missing from the graph, and the run exits 2.

A sweep of the 234 `.l4` files under `jl4/examples`, `doc`, `paper` and `skills` that carry a `#TRACE` (25 seconds each, `--max-states 2000`) gave 899 graphs from 177 files.
48 of those graphs, in 25 files, refuse an act for its `NUMBER`.
They come to 33 names, counting a name once per file and use.
Read by hand, 20 of the 33 are read by nothing but the act's own guard, or by nothing at all. The other 13 go on into the contract: into a receipt for the same amount, a ledger, or a running balance.

Stage 1 is for the 20.
It does not promise 20 complete graphs, because some of these contracts also have moves that are untried for another reason.

## 2. Why this is not the sampling R-L4 refused

R-L4 rules out a tool-chosen sample, and `doc/reference/regulative/explore.md` gives the reason: "`0` for every number would be a claim about numbers it never tried".
That objection stands, and it can be measured.
Replace the `amount` of `paper/icail/listings/lease.l4` by a finite choice, so that today's explorer can list it:

| amounts the explorer may try        | states | transitions |
| ----------------------------------- | ------ | ----------- |
| refused, as today                   | 54     | 117         |
| one: 1000                           | 65     | 166         |
| three: 999, 1000, 1100              | 74     | 242         |
| six: 0, 999, 1000, 1050, 1100, 5000 | 74     | 329         |

Measured again on 2026-12-29 with the edge of legalese/l4-ide#1503, by which a breach becomes final; before it, each graph had nine states fewer.

With one amount the graph lacks nine states, and nothing in the output would say so.
Three amounts, one from each side of each comparison, find every state that six find.

A **split** is different from a sample in one respect: it comes with a proof that nothing was left out.
The explorer tries one number from each class, and a solver shows that no number is outside every class.
Where there is no proof there is no split, and the act is refused as it is today.

## 3. What a class is

Fix a position, an act shape with its open numbers, the party who does it and the instant.
An event is offered to **every** obligation in force, not only to the one that suggested it, so the split has to look at all of them.

For each obligation in force of that party whose action pattern can match the shape, the outcome at a number is one of four:

- it does not match (a literal or an `EXACTLY` operand is some other value);
- it matches, and its `PROVIDED` is false;
- it matches, and its `PROVIDED` is true;
- working it out raises an error.

The list of outcomes, one per obligation and one per closing line (below), is the number's **signature**, and a class is all the numbers with one signature.

Probes, all with `l4 run`:

| contract                                                               | event     | what happened                                        |
| ---------------------------------------------------------------------- | --------- | ---------------------------------------------------- |
| `pay n PROVIDED n AT LEAST 100` `RAND` `pay m PROVIDED m AT LEAST 200` | `pay 150` | the first is fulfilled, the second still owed        |
| the same                                                               | `pay 250` | both are fulfilled, by one payment                   |
| `pay n PROVIDED n AT LEAST 100` `RAND` `pay 150`                       | `pay 150` | both are fulfilled; `pay 149` fulfils only the first |
| `pay n PROVIDED (10 DIVIDED BY n) GREATER THAN 1`                      | `pay 0`   | the run stops: division by zero                      |

So a split on the first obligation's guard alone would be wrong, and an error needs a class of its own.

**Lines that close a part of the contract.**
An event is offered to more than the obligations.
A closing line, `UNTIL PARTY … DOES pay n PROVIDED …`, reads it too, and so does an `EXPIRES` that ends on notice.
A signature that counts obligations alone is then wrong.

```l4
UNTIL PARTY Tenant DOES pay n PROVIDED n AT LEAST 500
  ((PARTY Tenant MUST pay m PROVIDED m AT LEAST 100 WITHIN 10)
   RAND (PARTY Landlord MUST repair WITHIN 20))
```

Both 150 and 600 satisfy the one duty to pay, so they would share a signature.
With `l4 run`, `pay 150` leaves the Landlord's repair owed, and `pay 600` ends the whole contract (re-run 2026-12-29).
So every closing line in force that can match the act has an entry of its own in the signature, with the same four outcomes.
A closing line can also go on to use the number.
A notice can name the last day itself (`EXPIRES ON d WHEN PARTY Tenant DOES give notice d`), and the `HENCE` of an `UNTIL` can read the number that ended it.
Two numbers with the same outcomes then lead to different positions, so such a number lives on (§3.1) and is refused.
Both were run with `l4 run` on 2026-12-29: after notice for day 20 a repair on day 30 is too late, and after notice for day 40 it counts; and after `pay 600` a refund of 600 is what is owed, while after `pay 700` it is not.
Nothing goes wrong today, because `l4 explore` refuses a contract with an `UNTIL` or an `EXPIRES`.
If that refusal is lifted before the signature counts closing lines, a split beside one must be refused.

**Claim.** If an open number does not live on (§3.1), two numbers with one signature, at one instant, lead to the same position.
This is argued from what taking an act reads, and is not proved.
The finite twin of the first contract agrees: 100, 150 and 199 lead to the same three positions, and 200 and 250 to another.

### 3.1. When a number lives on

The number must not occur, by the scope of its name, in the obligation's `HENCE`, or in its `LEST` where that is what the act leads to (a `SHANT`).
The same goes for every other obligation in force that the act could fulfil.
The same holds for a closing line: the number must not occur in its last day, in its withdrawal, or in what follows it.
A second `MUST pay amount` inside a `LEST` may be a new name spelled alike, so the test is on the resolved name and not on its text.
`the lease` above is such a case.

A number that lives on is refused as today, and the refusal says so: `the rule goes on to use it`.

A breach of a `SHANT` prints the act that broke it (`pay OF 101`).
That is a use, but a harmless one: the class's chosen number is printed, and at worst two breached positions that differ only in it are kept apart.

## 4. How the classes are found

1. Read each guard through the position's heap, as `boundActOf` does for its guard text (`jl4-core/src/L4/Lts/WhatIf.hs`), so that only the open numbers are left in it. A guard that still reads anything else unknown is refused.
2. Try ready numbers first: the numbers the guards and patterns compare with, either side of each, and zero. The **evaluator** gives each one's signature. This keeps the number that is printed a readable one, and the same on every machine.
3. Write each signature found as a formula, and ask the solver for a number that is in no class so far.
4. If it finds one, the evaluator gives its signature, which is a new class. Go to 3.
5. If it proves there is none, the split is complete.

This is the loop of CUTECat (Goutagny, Fromherz and Monat, ESOP 2025, arXiv 2410.18212): run with real values, then ask a solver for an input that would go another way.
It ends, because _k_ obligations and closing lines have at most 4 to the power _k_ signatures.

**One semantics.**
The evaluator decides every signature and makes every move.
The solver only suggests numbers, proves that none is left, and confirms which class a tried number is in, so the evaluator stays the reference semantics, as R-L1 rules.
If the solver's number does not have the signature its formula says, that is an `ENCODING DEFECT` and exit 4, as in `l4 prove`.

**What the solver's word covers.**
Only step 5: it is the one answer that a complete split rests on.
A wrong lowering of a guard could make step 5 prove too much, and a class would be missing in silence.
The guard is therefore also checked at the 64 points `l4 prove` uses (`L4.Prove.Sample`): the evaluator's signature at each must be a class already found.

**Each class is checked against its own number.**
Step 5 comes too early when the formula of a class is too wide, because the formula then covers numbers that belong to a class nobody has found.
So for every class found, the solver is also asked a question whose answer is known: is the number tried for this class in its formula, and in the formula of no other class?
If the solver says it is not, that is an `ENCODING DEFECT` and exit 4; a timeout or an `unknown` is a refusal, as below.
An example is `n AT LEAST 100` beside `n AT MOST 100`, with the first lowered by mistake as `GREATER THAN`.
The evaluator says that 100 satisfies both.
With the mistake, the formula for "both" holds for no number, 100 included, so the mistake is reported.

The check sees only the numbers that were tried.
Write the same two guards as `(n TIMES 2) AT LEAST 200` and `(n TIMES 2) AT MOST 200`, and make the same mistake.
They still meet at 100, but nobody wrote 100, so it is neither a ready number nor one of the 64 points.
Step 5 then finds nothing left, every number tried passes its check, and the class at 100 is missing in silence.
(With the right lowering, step 3 finds 100.)

The check needs a formula that holds exactly the numbers of its class.
An outcome that raises an error must therefore be written as "gives no value" (`asGives` on `main`, §6.1), and not left out.
Where the lowering reads a condition cautiously, and so may leave out a number that does have a value (`asCautious` on `unstable`), the split is refused: the check would otherwise report a defect where there is none.

**When it cannot.**
No solver, a timeout, a guard outside the prover's fragment or one it reads only cautiously, or more classes than `--max-acts`: refused as today, with the reason.
A `STRING` field, such as the currency beside an amount, does not stop a split if no guard reads it, but `unstable`'s lowering refuses the whole record for it. `main`'s ignores a field nothing reads.

### 4.1. What it costs

A split is asked for at each position, for each act with an open number, at each instant the act is tried.

| what is counted                                                                                                   | measured 2026-12-29         |
| ----------------------------------------------------------------------------------------------------------------- | --------------------------- |
| `the lease` with three amounts: acts tried, and instants they were tried at (`sublet` and `give notice` included) | 119 acts at 330 instants    |
| one question of this kind, starting z3 each time                                                                  | about 10 ms                 |
| 500 such questions in one z3 process                                                                              | about 16 ms for all of them |

So for `the lease`, at one question for each instant, the solver costs about 3 to 5 seconds if it is started each time, and well under a second if one process is kept.
That is an estimate and not a bound: §4 asks once more for each class the ready numbers missed, and the 330 instants include those of the two acts that have no number.
A guard that does not read the clock gives the same formula at every instant, so an answer kept by its formula saves most of the questions.
Checking each class against its own number adds one question for each class, and it is not in the estimate.
The z3 times are for a two-line question about one number, on a busy machine, with z3 4.16.0.
The 500 were asked with `push` and `pop`.
A guard with more numbers or with division will cost more, and that is not measured.

The larger cost is likely to be the evaluator's.
The check of §4 asks it for a signature at 64 points for each split, and each class adds a move to replay.
Neither is measured, because nothing is built.
For comparison, CUTECat's largest run took 6 h 37 min, of which 366 seconds were spent in the solver; the same paper reports that the solver takes most of the time on its small examples.

The bound of 4 to the power _k_ is for _k_ obligations and closing lines that can all match one act, and is reached only if their guards are independent.
`--max-acts` stops a split that grows past it, and the refusal says so.

## 5. What a reader sees

A transition names the class, and the number that was tried:

```text
  s0 -> s1  PARTY Tenant DOES pay amount, for every amount AT LEAST 1000 (tried: 1000)
```

- `first reached by` writes the number tried, so the path is still a `#TRACE` that runs.
- The coverage line gains a clause: `open numbers: 1 act split into 2 classes, complete by Z3 4.15.4, whose claim it is`.
- A class at which the contract raises is `UNTRIED`, naming the number and the error, and the run exits 2. It is a finding about the contract.
- A run whose splits are all complete, with nothing else refused or untried, exits 0.
- `--json` gives the class, the number tried and the SHA-256 of the script behind the proof. `--emit` writes the class into the label.

## 6. Where it goes

- `actsOf` (`jl4-core/src/L4/Lts/Explore.hs:3426`) already returns the acts to try and the refusals. The split is a third way to answer, beside `enumerateType`.
- The solver is passed in, as `L4.Prove.Engine` takes its `Solver` (`:136`), so `L4.Lts.Explore` starts no process of its own.
- The formulas come from the atoms the coverage command lowers: `lowerAtoms` on `unstable` (`jl4-core/src/L4/Prove/Lower.hs:803`), and `lowerAtomsBy` on `main`, with other arguments. **Write this against whichever survives the merge.**
- `l4 coverage` finds this split today for a rule that `BRANCH`es on the two guards of §3: three combinations witnessed, at 0, 100 and 200, and the fourth proved impossible.

### 6.1. What must land first

A refusal exits 2 today, and a complete split exits 0 (R-OA3).
So a split can turn a run that warned into one that does not, and every silent fault the explorer has then goes unannounced.
A measured case: `(ann SHANT tell WITHIN 4) RAND (ben MUST pay n PROVIDED n AT LEAST 100 WITHIN 7)` is refused for its number and exits 2.
Split by hand into two finite amounts it explored to 17 states and exited 0 with nothing untried, although the graph had the fault of legalese/l4-ide#1503 (a breach shown as "may still grow" after it is settled).
That fault is mended (2026-12-29): the same split now explores to 20 states and exits 0, and each breach that may still grow has an edge to the same breach made final.
Other silent faults are still open, among them those of legalese/l4-ide#1457.

1. The explorer's known silent faults are mended, or are named on the coverage line of a graph they can touch.
2. The prover has passed its own regression cases on the merged build, because R-OA3 lets its word decide exit 0. `main`'s prover was corrected for false proofs as late as 2026-12-28 (legalese/l4-ide#1519).

A reason to prefer `main`'s lowering: its `AtomSpace` has `asGives`, which says whether a condition gives a value at all (`jl4-core/src/L4/Prove/Lower.hs:1921` on `main` at `e19bc867b`).
That is the "raises an error" outcome of §3, and `unstable`'s has no such field: there `asScript` requires every condition to give a value, and `asUnguarded` asks about the same combination without that requirement.

## 7. Landed when

1. `lease.l4` explores to the 74 states of its finite twin, with the same arrows once arrows that differ only in the number are merged. Its `Landlord MAY` note stays `UNTRIED`, as it is now, so it still exits 2.
2. The contracts of §3 are fixtures. `pay 150` and `pay 250` lead to different positions, and the division by zero is named.
3. A split made with one guard left out on purpose, and one made with `AT LEAST` lowered as `GREATER THAN`, are each caught by a test. A third test keeps a known miss: a solver that says "none left" while a class that no tried number and none of the 64 points falls in is missing.
4. `jl4/examples/explore/brief/refused-number.l4` is still refused, because its number goes into a ledger. The reason changes and the exit status does not.
5. Without a solver, every output is what it is today, byte for byte.
6. The sweep of §1 is run again, and this file says how many of the 48 graphs changed.
7. `doc/reference/regulative/explore.md` says what a class is, under "Acts the rule leaves open", and lists the solver's claim under its silent failures, with one sentence on what a wrong "none left" would hide.
8. The contract with the closing line of §3 is a fixture: either `pay 150` and `pay 600` lead to different positions, or the split is refused.
9. The solver calls, evaluator runs and seconds for `lease.l4` are written into §4.1 in place of the estimate.
10. For every contract in the corpus that splits, the finite twin with two numbers of each class explores to the same graph, once arrows that differ only in the number are merged. One number shows that the arrow is right for that number; only a second, different number can show that the contract treats two numbers of one class differently. The solver is asked for a number that is in the class and is not the first, and the evaluator must give it the first one's signature. A class that holds a single number, such as `pay 150`, is listed as such.
11. A test compares `l4 explore` with `l4 run` on split contracts, and runs each class at both numbers, so each split arrow must give its class, the number tried and the second one. The comparison proposed in legalese/l4-ide#1541 (open on 2026-12-29) has no split contracts and would have to be extended.

**Not fixed by this:** the course's loan contract.
Its amount is read only by its guard, but its deadline is a name under `WHERE`, which the explorer does not work out, and its `Money` holds a `STRING`.

## 8. How it can fail

| failure                                                               | loud or silent                                             |
| --------------------------------------------------------------------- | ---------------------------------------------------------- |
| no solver, a timeout, a guard outside the fragment or read cautiously | loud: refused, exit 2                                      |
| the solver's number has another signature                             | loud: `ENCODING DEFECT`, exit 4                            |
| a class's formula leaves out its own number, or holds another's       | loud: `ENCODING DEFECT`, exit 4                            |
| the act's effect depends on the number in a way §3 does not list      | **silent**: a position is missing                          |
| a wrong lowering makes step 5 prove too much                          | **silent**, unless a number tried or a point of §4 hits it |
| a closing line reads the number and is left out of the signature      | **silent**: a position is missing                          |
| a fault the explorer already has, in a graph that now exits 0         | **silent**: the refusal used to warn                       |
| a guard that also reads the clock, tried at too few instants          | as today; `--grid 1` tries every one                       |

The fourth row is the one to worry about, and the closing line of §3 was a case of it, found by review.
Before building, read what the step and the `EVERY` joins take from an event besides its match and its guard (`L4.EvaluateLazy.DeonticStep`, `ContractFrame`, `Endings`).
The twin with two numbers of each class (§7, item 10) is the best test there is for it, and it can still miss: an effect that shows at one particular number is seen only if that number is one of the two.

## 9. Rulings (ruled 2026-12-29, in session, not on a bench)

Meng was asked the three questions together and answered "Yes, yes, yes."

- **R-OA1 Amend R-L4** as proposed there: a split with a proof is not a sample. **Recommendation: accept.** **Ruled 2026-12-29: accept.**
- **R-OA2 On by default, or behind a flag?** On by default changes the graph of a contract that is refused today, and only for someone who has a solver. **Recommendation: on by default, with `--no-split` to get today's answer**, because a refusal nobody lifts is a gap nobody sees. **Ruled 2026-12-29: on by default, with `--no-split`.**
- **R-OA3 Is a complete split good enough for exit 0?** It rests on the solver's word, as `proved impossible` does in `l4 coverage`, which exits 0. **Recommendation: yes, with the solver named on the coverage line.** **Ruled 2026-12-29: yes, with the solver named.**

## 10. Deferred: a number that lives on (D-L11)

Here two positions differ by a number, so a state must hold the symbol and what is known of it.
A hand-written model of the loan, changed to credit whatever is paid, ended by itself, at 6,177 paths and 12 seconds, with no states merged.
It ended because every payment is at least one instalment. A running account with no such floor need not end.
The open question is when two such states are the same, and it should be answered before any of it is built.
