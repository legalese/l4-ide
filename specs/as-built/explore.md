# Every position that a contract can reach, and what one party can bring about

Checked against `unstable` c68578ed20 on 2026-12-30: tests, code, and runs of an `l4` built from 9d3f151133, which has the same explorer.
`main` (release 1.7.126) has neither part.
A rule says what is right; "Ours", under it, says where our build does something else.

## Part 1: every position

Can this contract ever come to that?
`l4 explore` starts it and tries every move from each position that it finds, until no new one turns up.

```l4
DECLARE Person IS ONE OF Seller, Buyer
DECLARE Act IS ONE OF
    deliver
    pay HAS amount IS A NUMBER

GIVETH A DEONTIC Person Act
`the sale` MEANS
    PARTY Seller MUST deliver WITHIN 3
    HENCE PARTY Buyer MUST pay 100 WITHIN 7
          LEST PARTY Buyer MUST pay 120 WITHIN 14
```

`l4 explore sale.l4 --contract 'the sale'` finds six positions:

```text
s0 -> s1  PARTY Seller DOES deliver
s0 -> s2  time passes the deadline 3    (the seller is in breach)
s1 -> s3  PARTY Buyer DOES pay OF 100   (fulfilled)
s1 -> s4  time passes the deadline 7
s4 -> s3  PARTY Buyer DOES pay OF 120
s4 -> s5  time passes the deadline 21   (the buyer is in breach)
```

### The rules

- E1. A move is an act that a duty, permission or ban in force names, done by its party, or time passing a deadline or the day of a breach.
  `l4 run` makes each; nothing else reads the rules.
  An act that none names (paying 50) changes nothing and is not listed.
  Ours takes contract and start day from each `#TRACE`, or from `--contract` and `--at` (else day 0).
- E2. Two histories are one position if, whatever happens next, both go on alike: the same duties, for the same parties, with the same time left, and the same people to blame.
  Delivery on day 0 and on day 3 is one position: seven days are left after both.
  To merge two that differ makes a false "never".
  To keep apart two that do not only costs size; but a rule that starts itself again must come back to a position, or the search never ends.
- E3. These are easily taken for one position, and are two:

  | What differs                                                                                                           | Test                                                                  |
  | ---------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
  | What a name stands for: "the buyer must confirm `supplier`", who is another after the other bid                        | `doc/reference/regulative/explore-tender-example.l4`                  |
  | Who failed first, or whether both failed on one day                                                                    | `two clocks` in `jl4/examples/explore/breach-order/breach-order.l4`   |
  | Who lost a side of an `ROR`: they are named too if the rest fails on that day                                          | `lost side`, same file                                                |
  | Whether the day of a breach is over; until then another failure can join it                                            | `fidelity clause` in `doc/courses/foundation/wedding-vows-example.l4` |
  | With `RECORD` and `COMMIT`: what was recorded, if a rule or the question reads it; for a bare `RECALL`, who acted last | `jl4/tests-cli/fixtures/explore-kept-answers/who-acted-last.l4`       |

  So compare what things are, not how they print.
  Ours still merges two kinds and can then blame the wrong person, status 0 (#1457): a position already in breach does not say which side of an `ROR` a failure was on, and a breach that a barrier declares has no side.

- E4. Which days are tried.
  Every whole day from today to the next deadline, or, if nothing is running, to a last day that is given; then time passes (ours: `--grid 1 --until 90`, which also keeps the day in the position).

  For long deadlines that is too much, so by default ours tries an act only today; on the next deadline; on each opening; on each day that lets a deadline which the act starts fall together with one already running; on one day between each two of these; and, if nothing is running, on one day after them all.
  This choice is not enough for a "never":

  ```l4
  `the visit` MEANS
         (PARTY Ann MUST open WITHIN 10
            HENCE PARTY Ben SHANT enter WITHIN 2
                  HENCE PARTY Ann SHANT leave WITHIN 3
                        HENCE PARTY Ann MUST leave WITHIN 1)
    RAND (PARTY Ann SHANT leave WITHIN 12)
    RAND (PARTY Ann MUST leave WITHIN 13)
  ```

  Only opening on day 7 can keep this: 13 less 2, 3 and 1.
  So every deadline that follows from the act counts, whether time or a later act leads to it.
  By default ours finds no good end, and says that days 4 to 7 were left out.

- E5. No choice shorter than every day is known to be complete, and a list that rests on one must say so.
  Ours does not always:

  | What the default leaves out                                                             | Ours says                                       |
  | --------------------------------------------------------------------------------------- | ----------------------------------------------- |
  | A later deadline that meets a running one (`the visit`)                                 | status 2; use `--chains`                        |
  | The same, if the running one comes after two lapses in a row and the act before both    | nothing, status 0, also with `--chains` (#1651) |
  | A day that a rule reads: Ann may pay, `HENCE IF THE JOIN EQUALS 3 THEN BREACH BY Ben …` | nothing, status 0 (#1645)                       |
  | A day that the question reads: "was it paid on day 3?"                                  | a false "no", status 4 (#1645)                  |
  | Positions that differ only in the time left to a fixed day                              | status 2                                        |

  `--grid 1` finds them all, up to 256 days for an act (then status 2).
  A deadline of 2.5 gives status 2; an act on day 3.8, which `l4 run` takes, is left out without a word.

- E6. Amounts.
  An open choice among named values is tried value by value.
  An open number or text (`pay amount PROVIDED amount AT LEAST 100`) is refused, `REFUSED 1`, and never sampled.
- E7. "Not tried" (`UNTRIED`) is a move that exists and could not be made: an error in the run, a deadline that cannot be worked out, a duty that began only after a breach (also in `the visit`).
  In ours also the lapse of a duty due `BEFORE` a calendar date: its breach is not in the list (#1650).
  Ours says it needlessly of a duty or right with no `WITHIN` (#1646), and of `WITHIN days` when the rule is called with a number (#1281).
  If a rule hands on `n + 1` each round, no position comes back; after five rounds ours compares the name only, status 2.
- E8. "Never" and "always" need a complete list: every position gone through, every day that counts tried (E4), nothing refused or untried, no limit reached.
  Otherwise the answer is `unknown`.
  A case that shows the contrary is run again before it is printed, so it is real in any list.
  With `--until T` the answer holds up to day T.

  | Exit status | Means                                                                                                 |
  | ----------- | ----------------------------------------------------------------------------------------------------- |
  | 0           | complete, no question answered no or `unknown`; also `OUT OF REACH` (ours: also if nothing was there) |
  | 1           | a contract refused (E10), or a name or option that fits nothing                                       |
  | 2           | something refused or not tried                                                                        |
  | 3           | a limit reached (100 moves deep, 10,000 positions)                                                    |
  | 4           | `--always`, `--reachable` or `--stays` answered no                                                    |
  | 5           | complete, but a question is `unknown`                                                                 |

  If several hold: 1, then 4, 2, 3, 5.

- E9. What can be asked.

  | Question                                                 | How                                                                  |
  | -------------------------------------------------------- | -------------------------------------------------------------------- |
  | Is P true in every position? in some? once true, always? | `--always P`, `--reachable P`, `--stays P`                           |
  | Will P come about?                                       | `--eventually P`: always `unknown`, for a model checker              |
  | Can somebody be in breach?                               | no option; read the list, or `breached` in `--json`                  |
  | Who is to blame?                                         | `decisive` in `--json`: places in the list `breach`, from 0 (see W3) |
  | Is there a position where every move is a breach?        | no option; `SPEC EF (!breached & AX breached)` on the NuSMV file     |

  P is a rule that gives a `BOOLEAN` and reads what `RECORD` and `COMMIT` wrote, by inputs (at least one) with the names of the records: a `MAYBE` for the latest entry, a `LIST` for all.
  `main` has neither word, so there P must read the contract's standing (designed, not built).

- E10. A contract that it cannot follow is refused by name, status 1.
  Ours refuses what [`UNTIL` or `EXPIRES`](until-and-expires.md) can end, and every contract of a file that asks [what became of a duty](what-became-of-a-duty.md).

`main` has a start: `l4 lts --all` tries each act once, as early as it can be done, in up to 40 positions, and says so: "no way to end fulfilled was found" of `the visit`.

### Models for other tools

`--emit DIR` writes the graph, without days, records and what is still owed, for mCRL2, TLC and NuSMV ([how compared](../../jl4/examples/explore/harness/README.md)), TAPAAL and GraphViz.

### Who decided

Meng, October 2026: `l4 run` decides every move, refuse and never sample, which records count.
On 2026-12-29: the end of the day of a breach is a move of its own (#1610); faults of E3 are mended one by one ([explore](../../doc/reference/regulative/explore.md)).
Ruled, not built: open numbers in classes, with a proof that none is left out (2026-12-29); if a side of an `ROR` or `RAND` errs, the other still decides, so a position must keep who erred, when and why (2026-12-30, OR1, OR2 in [NORM-LOG-SPEC §6.1](../todo/NORM-LOG-SPEC.md)).
The default days of E4 were chosen in building.

### What it needs and touches

It needs a run that stops at any point and says what is owed, as `l4 lts` does.
On `main` a breach names one person, so rows 2 to 4 of E3 matter less.
What must E3 keep for each new word on duties, time or records?

### Known faults

Besides those above: #1191, #1192, #1225, #1282, #1283, #1369, #1374, #1383, #1504, #1574.
#1648, silent: where one party stands for several actors, a `MUST` hides the others' acts; Meng ruled that it be refused (2026-10-25).
What to compare instead of our printed text: [EXPLORER-IDENTITY](../proposals/EXPLORER-IDENTITY.md).

### Tests to take

`jl4/tests-cli/fixtures/explore-*/`; `main` reads 33 of the 41 files in `explore-breached/`.
To read, as they use our modules: `LtsExploreSpec.hs` and `ExploreAgainstRunSpec.hs` in `jl4-core/test/` (in CI, histories of two or three events, none with `THE JOIN`).

## Part 2: what one party can bring about

`--by Ann` says what Ann can make happen, whatever the others do.

```l4
DECLARE Person IS ONE OF Ann, Ben
DECLARE Act IS ONE OF disclose, ask

GIVETH A DEONTIC Person Act
`the secret` MEANS
       (PARTY Ann SHANT disclose WITHIN 30)
  RAND (PARTY Ben MAY ask WITHIN 10 HENCE PARTY Ann MUST disclose WITHIN 5)
```

`l4 explore secret.l4 --contract 'the secret' --by Ann` says `NEEDS COOPERATION`: once Ben asks, the two duties clash (ours: status 2, by E7).
From there (`--from-trace`) it is `OUT OF REACH`.

### The rules

- W1. `UNILATERAL`: she can make sure of the goal, whatever the others do.
  `NEEDS COOPERATION`: some course of events reaches it, but the others can prevent it.
  `OUT OF REACH`: none does, whoever moves.
- W2. It is a game.
  At each position the others move first, as often as they like; then she acts, or lets the next deadline pass, one at a time.
  Others who go round in circles do not stop her.
- W3. The goal is `--goal unblamed`, `fulfilled` (nobody ever is in breach), or a rule as in E9.
  `unblamed`: she is never among those whose failure decides a breach, the first in a `RAND`, the last in an `ROR`, with all who fail at that same moment.
  To be named is not enough:

  ```l4
         (PARTY Ann MUST pay WITHIN 3 LEST BREACH BY Ann)
    RAND (PARTY Ann MUST pay WITHIN 5 LEST BREACH BY Ben)
  ```

  `l4 run` can name both, but Ann's failure decides: `--by Ben` is `UNILATERAL`.

  A rule need hold only once, whatever follows: `is paid`, though Ben may then refund.
  A breach that she is not to blame for counts as reached; the answer says if others can end it so.

- W4. The answer is `unknown`, with the reason, if something left out of the list could change it; and on a complete list, with status 5,

  - if she stays clear only by repeating an act, and no deadline passes in between: `PARTY Ann MUST pay WITHIN 3 HENCE` the same again;
  - if it turns on a breach that names nobody.

  Ours is too careful (#1647): for Ben in `(PARTY Ann SHANT tell WITHIN 4) RAND (PARTY Ben MUST pay WITHIN 7)`, who need only pay, it says `unknown`.

- W5. It is no surer than the list: a day that was not tried is not in the game.
  Where E5's rule reads the day, ours says falsely that Ben can make sure never to be blamed.
- W6. The name is a party, an act, or the first words of an act: `--by Ann` also takes Ben's act `Ann pays`.
  So the answer lists the acts taken as hers.
  In a complete list, a name that fits nothing is refused, status 1.

`main`'s `l4 lts --all` says that once Ben asks "it can only end in breach".

### Who decided

Meng, 2026-12-22: the three words, W2, the goals, who is to blame (NL6), `unknown` for the repeated act (C3).
The default goal is assumed.

### Tests to take

To read: `jl4-core/test/LtsCureSpec.hs`, 1,500 small games against a second solver.
Of `jl4/tests-cli/fixtures/explore-cure/`, `main` reads `nameless`, `rent`, `guarantor`, `independent-duties` and three on names.

## The design record

- Part 1: [REGULATIVE-LOWERING-SPEC](../proposals/REGULATIVE-LOWERING-SPEC.md) §4 to §6, §9 the rulings; [SYMBOLIC-OPEN-ACTS-SPEC](../proposals/SYMBOLIC-OPEN-ACTS-SPEC.md) for open numbers.
- Part 2: [EXPLORER-BY-SPEC](../todo/EXPLORER-BY-SPEC.md).
- For users: [explore](../../doc/reference/regulative/explore.md).
