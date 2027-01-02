# Limits on one evaluation, and commands for a script

Checked against `unstable` 3e958e4345 on 2026-12-29: its code, fixtures, and runs of its `l4`.
`main` (release 1.7.126) refuses every flag on this page, has no `l4 list-exports` and no `l4 explore`, and its `l4 check` and `l4 run` take one file.
Nothing here needs anything else that `main` lacks.

## Part 1: limits on one evaluation

`forever n MEANS forever (n PLUS 1)` never ends, and two duties whose `LEST`s start each other double without end (`runaway.l4`).
On `main` neither had ended after 15 and 60 seconds.

### The rules

- B1. Four limits hold for each `#EVAL`, `#ASSERT`, `#TRACE` and batch row by itself; one more than N stops it.

  | Flag                      | Counts                                                                                                             | Unless given                               | Code                                                              |
  | ------------------------- | ------------------------------------------------------------------------------------------------------------------ | ------------------------------------------ | ----------------------------------------------------------------- |
  | `--max-steps N`           | calls of functions that take inputs, the library's too, not `PLUS`; and each hand-over of the events to a contract | 10,000,000; 100,000 if it collects a trace | `eval/too-many-steps`                                             |
  | `--max-open N`            | duties open at once, the alternatives of an `ROR` too; failures joined into one breach                             | 10,000                                     | `eval/too-many-open-obligations`, `eval/too-many-joined-failures` |
  | `--eval-timeout SECONDS`  | time, in whole seconds                                                                                             | no limit                                   | `eval/over-time-limit`                                            |
  | `--max-eval-memory-mb MB` | all memory asked for, also what was given back                                                                     | no limit                                   | `eval/over-memory-limit`                                          |

  `none` lifts the first two; 0 is refused.
  The depth of 1,000,000 that `main` has (`eval/stack-overflow`) stays; only `--max-memory` moves it (B5a).

- B2. The message names the limit, the rule and place reached, and the flag.
  It is an error, also after an [unknown fact](unknown-facts.md), with `"limit": "steps"` (`"obligations"`, `"breaches"`, `"time"`, `"memory"`) in `--json` and `list-exports`; a batch row has only the text.
- B3. The exit status is 1 from `run`, `batch`, `trace` and `list-exports`, 2 from `coverage` and `explore`, and 3 from `prove`, which says "unknown".
  From `l4 lts` it is 0: "Standing: could not be worked out", or `"status": "notEvaluated"` in `--json`.
- B4. Answers already found are kept.
  After `--max-steps` or `--max-open` the next directive is evaluated, and so is the next row under `--continue-on-error`.
  After the other two nothing more is: each later directive, also in the command's later files, says "I did not evaluate this" (`eval/not-evaluated`, `"evaluated": false`), and a batch ends.
  A stopped evaluation shows nothing of its own.
- B5. Those commands, `verify` and the REPL take the flags; `coverage` counts 100,000 steps for each candidate.
  `prove`, `lts` and `explore` also stop at 2,048 MB in use (`--max-memory-mb`).
  The editor has the two counts, and no flag.
- B5a (from `main`'s #1687, 2027-01-02). `--max-memory MB` on `check`, `run`, `lts`, `trace` and `batch` raises or lowers together the duties open at once, the depth of calls, and the branches listed for a `CONSIDER`; at 500 each is as it is without the flag.
  A limit named by itself wins, `--max-steps` is not changed, and the memory of the program is not limited by it.

### Who decided

Meng ruled on 2026-11-20 and 21 the two counts, their numbers, that they are on by default and give an error on that directive alone, that time and memory are asked for and stop the run, and that every command that evaluates has them.
The flags' names and the 100,000 were chosen in building.

Ask: does any command read an answer off a stopped evaluation?

Known fault: a contract stepped by one `EVALTRACE` for each event counts its open duties again each time (legalese/l4-ide#1340).

Tests: `jl4/tests-cli/CliTest/Budgets.hs`; the files of `fixtures/budgets/` beside it pass `l4 check` on `main`.

## Part 2: commands for a script

- B6. In a row of `l4 batch`, `{}` as a value means `null`, so a `MAYBE` record sent as `{}` is `NOTHING`; on `main` it is a record whose own `MAYBE`s are empty.
  Both call the row a success, and neither says anything:

  ```l4
  DECLARE Address HAS unit IS A MAYBE STRING

  @export Whether an address was given
  GIVEN home IS A MAYBE Address
  GIVETH A BOOLEAN
  `has an address` MEANS CONSIDER home WHEN NOTHING THEN FALSE, OTHERWISE TRUE
  ```

  The row `{"home":{}}` gives `false` on `unstable` and `true` on `main`; `{"home":{"unit":null}}` gives `true` on both.
  Where the record is no `MAYBE`, `{}` is an error, also if all its fields are `MAYBE`s, which `main` accepts.

- B7. `l4 batch --presumption hard` makes a row an error if it leaves out a `MAYBE` input or field, or has a name that matches no input ("Unknown field 'waved' (did you mean 'waived'?)").
  Under `soft`, the default, what is left out is `NOTHING`, listed under `presumed` if the answer read it, and the name is ignored with one warning at the end.
  `main` does as `soft`, without `presumed` or the warning.
- B8. `l4 check a.l4 b.l4` and `l4 run a.l4 b.l4` take the files in order, each under a line `== a.l4`, with the results that it has alone.
  A file with an error, or that cannot be read, does not stop the others.
  The exit status is 1 if any file failed, wherever it stands; the last line, on standard error, is `l4 check: 2 of 3 files failed: bad.l4, nothere.l4`.
  With `--json`, one line for each file: `{"diagnostics":[],"file":"good.l4","ok":true}`.
  `l4 a.l4 b.l4`, without the word `run`, is refused.
- B9. `l4 list-exports a.l4 b.l4` prints one JSON line for each file, with its own `@export` rules and not those of files that it imports.

  ```l4
  @export The notice period in days
  `notice period` MEANS 30
  ```

  gives, among its `exports`, `{"name":"notice period","description":"The notice period in days","default":true,"returns":"NUMBER","params":[],"status":"success","value":30}`.
  The `status` is otherwise `needs input`, `refused`, `not exportable`, `undetermined` or `error`.
  The last two, or a file that fails, make the exit status 1.

### Who decided

Meng ruled on 2026-10-01 that `{}` means `null`, and `soft` and `hard`, for usual values written with `TYPICALLY`, since removed: the `MAYBE` is what is left.
Claude chose the rest, `{}` for a record included, pending his review.

Known faults: `list-exports` calls `LIST rate, 1` a success while `rate` is unknown.
A name inside a record that matches no field passes without a word, under `hard` too.

Tests: `ManyFiles.hs`, `ListExports.hs` and `UnknownNames.hs` in `jl4/tests-cli/CliTest/`; of their files only `batch-typically-section.l4` needs what `main` lacks, a section `GIVEN`.

## The design record

Part 1: [UNKNOWN-EVALUATION-SPEC §4.13](../todo/UNKNOWN-EVALUATION-SPEC.md#413-conflicts-for-meng), under C4.
Part 2: [TYPICALLY-ONE-BEHAVIOUR-SPEC §4.2 and §5](../todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md) for B6 and B7; the rest has only its users' pages, `list-exports.md` in `doc/reference/syntax/` and `run.md` in `doc/tutorials/getting-started/l4-cli/`.
