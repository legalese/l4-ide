# `l4 explore --by NAME`: what a party can bring about

Status, checked 2026-12-29 against `unstable` 3e958e4345: built and on `unstable`: `l4 explore FILE --by NAME`.
Only the printing of the route by which the party gets there (§6) is not built.
`main` has no `l4 explore`.

> What is built, for a reader who starts from `main` (checked 2026-12-30): [what one party can bring about](../as-built/explore.md#part-2-what-one-party-can-bring-about).

**Status (older):** written 2026-12-23, with the pull request that adds the flag (since merged into `unstable`).
Checked against the code at the head of that pull request by function name and file, and against the tests it adds (34 examples in the CLI block `l4 explore --by says what a party can bring about`, 20 in `LtsCureSpec`).
What is built is marked **built**, what is written down and not built is marked **not built**.
The rulings in §2 are Meng's, relayed by GM (a Claude session) on 2026-12-22; the default goal (§2, "The default goal") is not one of them.

## 1. What it answers

A reader who has drawn a contract's graph with `l4 explore` can ask what one party, NAME, can make happen: can the tenant make sure the repair is made, whatever the landlord does, or only if the landlord lets it, or not at all?
The answer is one of three words, or "unknown", and it is read off the graph the explorer drew.
It is not a claim about the contract beyond that graph.
Where the graph is not complete, an answer is given only if no state the explorer did not finish can change it (§4).

```sh
l4 explore lease.l4 --contract lease --by Lessee --goal 'the repair was made'
```

```text
By Lessee, goal: the repair was made:
  NEEDS COOPERATION: Lessee can reach it only if the others let it happen, in the model
  The acts taken as Lessee's: PARTY Lessee DOES repair
```

## 2. The rulings

All four are recorded here as printed on the bench, with Meng's note where there is one.
The bench is "Cure Rulings", collection `gm-cure-1210`, https://claude.ai/artifact/CedHYuLdw9nmncHGQjrAK3 (published 2026-12-10).
Cards C1 to C3 were marked on 2026-12-22 between 06:41 and 06:43 UTC.

1. **C1, accepted, option A, "A, with two rules"** (2026-12-22): "unilaterally" means the others cannot stop it at any step.
   Rule 1: the others' going round in circles counts for nothing.
   Rule 2: waiting is the party's own choice, one deadline at a time.
   **built**: the circle rule and the single earliest deadline, `L4.Lts.Explore.Cure`.
2. **C2, accepted, option D, note "but i still haven't chosen norm log names, have i. i guess i need to do that first."** (2026-12-22): UNILATERAL, NEEDS COOPERATION and OUT OF REACH, as fixed words, with the party named beside them.
   The words do not wait for the Norm Log Names bench; only their lines of meaning may be reworded after NL6.
   **built**: the words and the party are in `L4.Lts.Explore.By.className`.
3. **C3, accepted, option B, note "B, with two changes"** (2026-12-22): `--goal` takes a boolean decision of the module, `unblamed` (it can make sure it is never named in a breach) or `fulfilled` (it can make sure nobody ever is).
   "unknown" where staying clear means repeating an act.
   The output says so when the route leaves someone else in breach.
   There is no `--cure` flag.
   **built**, except that the output does not print the route (§6).
   The ruling also said `--by` without `--goal` is an error until NL6 is ruled; "The default goal" below says what replaced that.
4. **NL6, option C** (2026-12-22, typed by Meng in the GM session; the bench page was not marked): NAME wins when the goal holds, or when there is a breach and the verdict of CSL (the earliest breach decides, and a tie blames all of those at that instant) does not name NAME.
   Both in breach at the same moment is a loss.
   A state the explorer cut short reads unknown.
   **built**: the verdict is the evaluator's own, which the explorer keeps in each breached state (`snVerdict`, legalese/l4-ide#1223).
   NL7, the second part of that bench, is open.

### The default goal

`--by` without `--goal` means `unblamed`.
This is **assumed, not ruled** (GM, 2026-12-22, once NL6 was ruled).
The output does not use those words, which are this project's own: the first line says that the goal is the default and how to ask about another (`By Lessor, goal: unblamed, the default; use --goal to ask about another:`).
It is cheap to change: one case in `L4.Lts.Explore.By.byGraph` and the line in `byLines`.

## 3. The game

**built**, in `L4.Lts.Explore.Cure`, a pure module with no knowledge of the explorer.
At each state the others move first, by any number of their acts.
Then NAME acts, or lets the single earliest deadline pass.
Then the next state is reached and the others move again.

- **A goal to reach** is a least fixpoint.
  A state is won when every move of the others keeps to won states and NAME has a move into one.
  A whole circle of the others' moves is won when every way off it is won and NAME can still get to a win from every point on it: that is the circle rule, and it is why the others cannot stop NAME by going round for ever.
  A state where the goal already holds ends the play, so it is no part of a circle: the others' moves out of it are not counted, and a state they can reach only through it is not one they can reach.
  (A first version took whole components of the others' graph with goal states in them, and read UNILATERAL as NEEDS COOPERATION wherever a goal or an open state lay on the others' circle. A blind review found it, with the reference solver of the spec sharing the misreading.)
- **A goal never to be in a bad state** is a greatest fixpoint, and needs no end to the contract.
- **The three words**: UNILATERAL is won; NEEDS COOPERATION is not won but some course of events, of anyone's moves, reaches the goal; OUT OF REACH is neither.
- **unknown** is a three-valued run.
  The fixpoint is run twice, once reading every open state (§4) as good for NAME and once reading it as bad, and the answers must agree.
  For a goal never to be in a bad state the two runs also differ in whether a cycle of NAME's own acts that has no tick on it counts as a way to go on for ever: it does in the run that reads open states as good, and does not in the other, so a rent paid again and again, which shows no time passing, is not settled.
  A verdict that is provisional, and a decisive failure that names nobody, are each read both ways in the same manner, and the answers of all the readings must agree.
  (So the build says `unknown`, exit status 5, for Ben in `(PARTY Ann SHANT tell WITHIN 4) RAND (PARTY Ben MUST pay WITHIN 7)`, who need only pay: #1647, checked 2026-12-30.)

`LtsCureSpec` has hand-built graphs for the cases the bench names (the porch light the others switch on and off for ever, the rent, open states, an open state that was drawn with moves, a circle that runs through the goal) and 1500 small games, drawn the same way each run, against a reference that does not share its method: for a goal to reach, the nested fixpoint that the rules state outright (the party wins when the goal is reached or when it moves only finitely often), with no components and no circle rule in it; for a goal never to be in a bad state, the greatest set that keeps itself in, found by trying every subset of the states.
That agreement shows the fixpoints compute the closure they are meant to; the semantics are checked by §5.

## 4. Open states

**built.**
A state is open when some move out of it was not drawn: a move that was not drawn can be the others' (and spoil NAME's win) or NAME's (and make one), so no answer may rely on the moves that were drawn from it.

A state is open if any of these holds:

- an untried note of the coverage line places it (`unAt` on `UntriedNote`), or a note that cannot be placed leaves every state open (`openStates`);
- the explorer left it unexpanded at the depth bound, or kept a successor of it out at the state bound, or did not take a tick of it past the clock bound, or refused an act there (`gOpenAt`);
- it names a norm that the explorer cannot draw (`snUnread`, legalese/l4-ide#1225);
- a goal that is a decision of the module could not be worked out in it (the checker's label for it is not TRUE or FALSE), which is neither read as false nor guessed;
- it has no move and is not terminal.

UNILATERAL survives an open state only if NAME's winning route avoids every open state, and OUT OF REACH never survives an open state that can still be reached.
Otherwise the output says `unknown`, "Not settled: the graph has …", and names what is untried.
For the contracts of §5 that is what happens to the porch contracts without `--chains`, whose graphs leave ties through chains of acts untried; with `--chains` their graphs are complete and the answers are the bench's.
`--until` makes a state whose next deadline falls past the bound open, for the same reason.

## 5. The cases

The CLI block takes each case the cards give an answer for, from the cards' own words, written before the first run; the fixtures are in `jl4/tests-cli/fixtures/explore-cure/`.

| contract, position                                | party, goal             | answer                                           |
| ------------------------------------------------- | ----------------------- | ------------------------------------------------ |
| `porch` (the lessor switches the light for ever)  | Lessee, the repair made | UNILATERAL (`--chains`)                          |
| `porch-one-act` (one toggle button)               | Lessee, the repair made | UNILATERAL (`--chains`)                          |
| `porch-once` (on, off, on again)                  | Lessee, the repair made | UNILATERAL                                       |
| `porch`                                           | Lessee, `unblamed`      | UNILATERAL (`--chains`)                          |
| `porch`                                           | Lessor, the repair made | NEEDS COOPERATION (`--chains`)                   |
| `lease` (access, which only the lessor can grant) | Lessee, the repair made | NEEDS COOPERATION                                |
| `lease`, after the lessor grants access           | Lessee, the repair made | UNILATERAL                                       |
| `lease`, day 6 with no access                     | Lessee, the repair made | OUT OF REACH                                     |
| `lease4` (deposit, then the lessor may lock)      | Lessee, the repair made | NEEDS COOPERATION, also after the deposit        |
| `latelock` (a lock that opens at a deadline)      | Lessee, the repair made | NEEDS COOPERATION                                |
| `t2-shant-fine` (a lock, then a fine)             | Lessor, `unblamed`      | UNILATERAL, resting on the lessee's breach       |
| `t2-shant-fine`                                   | Lessee, the repair made | NEEDS COOPERATION                                |
| `rent` (paid every 30 days, for ever)             | Tenant, `unblamed`      | unknown                                          |
| `nameless` (`MAY pay WITHIN 10 … LEST BREACH`)    | Buyer, `unblamed`       | UNILATERAL                                       |
| `nameless`, day 11                                | Buyer, `unblamed`       | unknown (the breach names nobody)                |
| `nameless`, day 11                                | Buyer, `fulfilled`      | OUT OF REACH                                     |
| `relay-seq-breach`, after Ann's step on day 2     | Pat, the job done       | UNILATERAL, resting on Bob's breach              |
| `relay-seq-breach`, at the outset                 | Pat, the job done       | NEEDS COOPERATION                                |
| `relay-par-breach`, at the outset                 | Pat, the job done       | UNILATERAL, resting on the others' breach        |
| `relay-seq-day7`, after Ann's step on day 7       | Pat, the job done       | NEEDS COOPERATION (Bob's breach ties with Pat's) |

## 6. Not built, and limits

- **The route is not printed.**
  C3 asked that the output say when the route leaves someone else in breach.
  **built** as a line, "The win rests on another's breach in some of the others' plays", printed where NAME can make sure of the goal and cannot make sure nobody is ever in breach: whatever NAME does, some play of the others ends in a breach that is not NAME's.
  It does not say that NAME's own route involves a breach (with independent duties, if the other party does its part nobody is in breach), and it does not show the route.
  Printing the route is **not built**.
- **The cases not run.**
  The bench's `t6_skip` (a prohibition kept for 20 days, which a jump to its deadline would get wrong) and the other positions the cards name (the relay on days 1, 8 and 21) are **not run** here.
- **A graph that is not complete** gives `unknown` wherever the untried part can change the answer, and the exit status stays the coverage's: 2 for untried or refused, 3 for a stop, 5 where only the answer at the outset is unknown.
- **A name that is spelled like no act** of a graph that has acts, that is complete, and that no breach names, is refused, exit 1, as a `--fair` name is.
  A party that has no act of its own and is only named in a breach is not refused.
  Where a graph has no act at all (after the last deadline), or was cut short, the name is not refused and the answer is read there.
  A name that the file writes in backticks is matched with or without them, both as an actor and as the party a breach names.
  Parties built by one constructor are one party to `--by Person`, and `--by 'Person OF Ann'`, the layout of the party, names one of them.
- **A cycle of NAME's own acts with no deadline passing on it** makes a goal never to be in a bad state `unknown`, as the rent is.
  The reading that refuses the credit does it by dropping the act edges inside such a cycle, so it is more cautious than it needs to be where NAME needs one of those acts once on the way into a loop that has a deadline in it: the answer is then `unknown` and the run exits 5 though a finer reading would settle it.
  Never a wrong definite answer.
- **`--dot`** writes the answer to standard error, as it does the coverage line; `--json` writes it under `by`.
- **The others are one player.**
  Every act that is not NAME's is the others', and they are taken to choose against NAME.
  A contract whose other parties are known to cooperate is not modelled; that is what NEEDS COOPERATION says.
- **Instants.**
  The explorer tries an act at the instants its scheme picks, so an answer is about those and about the deadlines, not about every instant between them.
  `--grid` tries more.
