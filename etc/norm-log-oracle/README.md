# The norm-log oracle

A contract in L4 can end by `UNTIL`, by `EXPIRES` or on a notice, and its clauses can ask the norm log what became of a duty, a permission or a ban (`OUTSTANDING`, `EVER FAILED`, `REPAIRED` and six more words).
This folder holds a second program that says what each of those questions answers, and a check that compares it with `l4 run`.
It makes small contracts with fixed seeds, runs a trace on each, puts some thirty reads to it, and wants the same answer from both.

The check runs on every pull request that builds the compiler (the "Compare l4 with the norm-log oracle" step of `.github/workflows/pr-checks.yml`) and in `etc/verify-branch.sh`.
The CI step and the branch check must not be carried to `main` before the words that read the norm log (`OUTSTANDING`, `EVER FAILED`, `REPAIRED` and the rest) are there: `main` has none, so its `l4` cannot run the files and the check fails every read (see below, on an `l4` that cannot run the files).

## Written from the specification

The program is written from `specs/todo/UNTIL-SPEC.md`, `specs/todo/NORM-LOG-SPEC.md`, the pages in `doc/reference/regulative/` and the example files, and never from the implementation.
That is what makes its agreement with `l4` worth something, so it has to stay so:

- Whoever changes the program does not read `jl4-core/src` or `jl4-lsp/src` for it.
- A change to an answer of the program cites the rule or ruling that it follows: a section of a specification, a ruling recorded in a specification or a page, or a decision with its date.
- "To agree with `l4`" is not a reason to change it.
  If the two differ and the documents decide the point, one of the two is wrong, and the document says which.
- If the documents do not decide the point, the program carries a flag instead of an answer that is trusted.
- A change to a rule in a specification changes the program in the same pull request.

## Run it

```sh
python3 etc/norm-log-oracle/ci.py --l4 "$(cabal list-bin exe:l4)"   # the fast set, which CI runs
python3 etc/norm-log-oracle/ci.py --selftest                        # the program's own tests; no l4 needed
python3 etc/norm-log-oracle/run.py large --l4 L4 --jobs 4           # every family at its full size
python3 etc/norm-log-oracle/run.py show notice:15100007 --l4 L4     # one contract, both answers for each read
```

It needs Python 3.9 or newer and nothing else.
The library path is this repository's `jl4-core/libraries` unless `--lib` says otherwise, and `--work DIR` keeps the `.l4` files and what `l4` printed.

## What it prints, and what makes it fail

The table has a row for each family: how many reads were put, how many `l4` answered, how many of those agree and differ, how many it refused by name, and how many of the compared reads carry a flag.
The run fails, and names the family or the read, when:

- a family has no answered read, because then nothing was compared;
- a read differs and carries no flag;
- a read differs and none of its flags has a row in `known.json`;
- `l4` refuses more of a family's reads than that family's own bound in `families.json`;
- `l4` stops with a text that is no known refusal (`REFUSALS` in `run.py`), gives no result, or refuses the file;
- `l4` says that it knows a record party only as it was written, where every norm of that party that the read can be about has met an event;
- a hand-written case that was answered is now refused;
- a row of `known.json` no longer differs;
- a rule of the oracle can be made wrong and no read notices, and `known.json` does not list it.

If `--l4` names no file, the run stops at once with that message and exit status 2.
An `l4` that cannot run the files, for example one that is not an `l4`, or is older than the library it is given, fails every read: the output opens with "l4 evaluated nothing in the file" many times over, and ends with a count.
Run that `l4` on one file, kept with `--work`, before reading the rest.
This program does not compare the results of whole contracts, only the reads.
Where a row of `known.json` says what the result of a contract is, that was read from `l4 run` when the row was written.

To look into a difference, run `run.py show` with the name that the failure gives, then read the section that the rule comes from.
Decide from the document which of the two is wrong before touching either.

## Flags

A flag is a mark that the oracle puts on a read whose answer turns on a point that the documents do not decide.
The read is compared all the same, and the table counts it; the flag only says that a difference there is not by itself a fault of `l4`.
`FLAGS` in `sim.py` lists every flag, the section, and what is open.
Where the specification lists a point as an open question (UNTIL-SPEC section 1.7), the flag names the question and says which of its answers the program reads.
Three kinds are told apart: `open` (the documents are silent), `recorded` (the documents decide it and say that `l4` does otherwise) and `pending` (a known difference with a row in `known.json`).

Only a change to the specification that decides the point removes a flag, and the same pull request removes the flag from `sim.py`, makes the oracle follow the decision, and adds a case to `regressions/`.
A flag is added when a new shape meets a point that is open, with the section named; it is never added to make a difference go away on a point that is decided.

## Known differences

`known.json` has a row for each difference that has been filed and not yet mended: the flag that marks its reads, the issue, a line about it, and the smallest file that shows it.
They do not fail the run, and it prints how many reads each row accounts for.
With no row it prints "none".
On 28 December 2026 there are five, for #1481, #1490, #1508, #1509 and #1515.
A row for #1482 was retired that day, because UNTIL-SPEC (section 6.3, rule 11) now says what `l4` does; its section 1.7 leaves the point open, so the reads carry an open flag.

### Retire a known difference

When a change mends the fault, the run fails with "row for #N no longer differs: retire it".
The same change then:

1. deletes the row from `known.json`;
2. deletes the flag from `FLAGS` in `sim.py` and from the place that sets it;
3. takes the rule named in `explained_by` off the list `mutants_not_caught` in `known.json` and off `NOT_CAUGHT` in `test_oracle.py`, because a read has to notice it from now on, and with it every other rule that is on the list only for that row;
4. writes `"answers"` for `"differs"` in the file in `regressions/` (or leaves `"l4"` out, which means the same).

If the specification was changed instead of `l4`, step 2 also makes the oracle follow it, and the answers in the file change.
The rule in `explained_by` is then the right one, so `mutants.py` loses it, and gets the wrong version of the new rule if the specification decides the point.

## Rules made wrong on purpose

`mutants.py` lists the rules of the oracle one by one, each with its section and with what a wrong version says.
The fast set makes each of them wrong in turn and compares again with the same answers of `l4`: at least one read without a flag has to differ, or the set would not notice if `l4` broke that rule.
A few cannot be told from the right rule; `known.json` lists them with the reason, and `test_oracle.py` holds the list to those names, so that it cannot grow unseen.
`ci.py --count-all` prints how many reads notice each rule.

## The contracts

A contract is named `family:seed`, and the same name always gives the same contract and trace (`gen.py`, `families.json`).
The reads are aimed with the oracle, at norms that exist at that point of the trace, so a change to the oracle can move some of them.

The fast set has 415 contracts from eleven families and the hand-written cases of `regressions/`.
It was chosen on 28 December 2026 in two steps.
The first is the first few seeds of each shape of each family, 331 contracts.
The second is a greedy cover: contracts were added, from the large run and from further seeds of the shapes in question, aiming at four reads of three contracts for each rule in `mutants.py`.
The family `records` was added on 30 December 2026, with the first two seeds of each of its nine shapes, 18 contracts.
A few rules that no family reaches with an answered read are noticed only by hand-written cases.
The least that any rule has, of those that can be noticed, is three reads of two contracts.

`regressions/` holds one small case for each shape that found a fault, with the issue or pull request number in the file's name, and the controls that belong to it.
Each read has the oracle's answer, and says whether `l4` answers it, refuses it by name (`"l4": "refuses"`) or is known to differ.
`rules-the-families-do-not-reach.json` holds cases for rules, not for faults.
To add a case, copy a file, write the answer from the documents, and run the selftest.

Each family's bound on refused reads is the share measured on the build of 28 December 2026 (for `records`, 30 December 2026) plus five percentage points, rounded up.
Raise one only with the reason for the new refusals in the pull request.

## The large run

`run.py large` runs all eleven families at full size: 3,785 contracts and 129,110 reads, about four minutes with four processes on a laptop.
CI does not run it.
Run it after a change to how a contract runs, to the norm log or to the oracle.
On 28 December 2026, on a build of `unstable` with the fix for #1479, it gave:

| family         | contracts |     put | after the clock | answered |   agree | differ | refused | share | flagged agree |
| -------------- | --------: | ------: | --------------: | -------: | ------: | -----: | ------: | ----: | ------------: |
| last-day       |       495 |  14,850 |             723 |   13,018 |  13,018 |      0 |   1,109 |  7.9% |         2,837 |
| notice         |       480 |  14,400 |             762 |   12,458 |  12,458 |      0 |   1,180 |  8.7% |         1,485 |
| breached-first |       360 |  12,960 |             622 |   11,068 |  11,068 |      0 |   1,270 | 10.3% |         1,985 |
| kinds          |       300 |   9,000 |             436 |    8,073 |   8,073 |      0 |     491 |  5.7% |         2,232 |
| dated          |       300 |   9,000 |             431 |    7,996 |   7,992 |      4 |     573 |  6.7% |         1,469 |
| corners        |       420 |  12,600 |             594 |   11,407 |  11,407 |      0 |     599 |  5.0% |         2,525 |
| narrow         |       320 |  12,800 |             618 |   11,970 |  11,970 |      0 |     212 |  1.7% |         3,464 |
| until          |       600 |  24,000 |           1,211 |   20,737 |  20,737 |      0 |   2,052 |  9.0% |         4,125 |
| until-remedy   |       300 |  12,000 |             574 |   10,643 |  10,643 |      0 |     783 |  6.9% |         1,929 |
| until-choice   |       120 |   4,800 |             252 |    4,359 |   4,359 |      0 |     189 |  4.2% |         1,953 |
| all            |     3,695 | 126,410 |           6,223 |  111,729 | 111,725 |      4 |   8,458 |  7.0% |        24,004 |

All 4 differences belong to the row for #1481.

The family `records` is later than that table.
On 30 December 2026 its 90 contracts gave 2,700 reads put, 134 of them after the clock, 2,292 answered, all of which agree (500 of them flagged), and 274 refused, 10.7%.
Of the refused reads, 38 ask about a record party that no event has met: `l4` knows such a party only as it was written, where it knows a name from the start.

## What it does not cover

`NOT-COVERED.txt`, which every run prints at its end:

```text
What this check does not cover:
- Only `l4 run` is asked. `l4 batch`, `l4 explore`, `l4 lts`, the REPL, the service, the language server and the WASM build are not.
- Only the nine words that read the norm log are compared: not the verdict of the contract, who is blamed, the residual that is printed, the entries of the log, the text or presence of a note, or what `l4 check` says.
- A read that l4 refuses is counted and named, not judged: the check does not say whether the refusal was needed. A read as of an instant after the clock has to be refused, and that is all that is checked of it.
- A read that carries a flag tells less than one that does not: the documents do not decide its point, and the flagged column of the table counts how many there are.
- Every random contract has an ending (UNTIL, EXPIRES or a notice). Contracts without one are only in the hand-written cases of regressions/.
- A read in the PROVIDED of an ordinary act is in one shape (a permission beside an UNTIL) and in the hand-written cases.
- Times are whole days, and reads are put at an event or half a day or a day after it. A last day with a fraction of a day is not tested.
- Traces that start on a date: whole days only, six shapes of EXPIRES, no notices. BEFORE and a deadline written as a date are not covered.
- Windows on an ending line: AFTER and WITHIN on an UNTIL line, in one shape. A PROVIDED that reads the log on an ending line: on UNTIL lines, and never in a heading that also has an EXPIRES.
- An EVERY group under an ending: one shape with EXPIRES and one with UNTIL, two members, a duty; much of it is flagged.
- A rule that starts itself again: only under notices, and in one hand-written case.
- No RECORD, COMMIT or RECALL, no BECAUSE, no rule input, no party or act that is worked out, no act whose argument matters but the day of a notice.
- An ROR that is not run in step (a side that can refuse, or that reads an input nobody supplied) is not generated.
- An ROR inside a part that ends: two sides in the families, up to three in the hand-written cases. An ROR round a part that can end is in neither. An ROR that is settled after the ending, by a remedy that was kept, is only in the hand-written cases, and so is a remedy that is owed in a RAND when that RAND is a side of an ROR.
- One history per read, given in one call: no EVALTRACE that goes on from an earlier one, and no event dated before the one it follows.
- The oracle is one reading of the specification. Where that reading is wrong and l4 has the same one, nothing here shows it.
```

## Files

| file              | what it is                                                          |
| ----------------- | ------------------------------------------------------------------- |
| `sim.py`          | the oracle: runs a contract on a trace and answers the reads        |
| `model.py`        | contracts, traces and reads as data, and how they are written as L4 |
| `gen.py`          | the families of contracts                                           |
| `run.py`          | runs `l4`, reads what it printed, compares; the large run; `show`   |
| `ci.py`           | the fast set                                                        |
| `mutants.py`      | the rules that are made wrong on purpose                            |
| `families.json`   | seeds, sizes and the bounds on refused reads                        |
| `known.json`      | known differences, and the rules made wrong that no read notices    |
| `regressions/`    | hand-written cases: past faults with their numbers, and a few rules |
| `NOT-COVERED.txt` | what the check does not cover                                       |
| `test_oracle.py`  | the program's own tests                                             |
