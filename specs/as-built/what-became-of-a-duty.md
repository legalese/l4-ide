# Asking what became of another duty, and when an act was done

Checked against `unstable` 3e958e4345 on 2026-12-29: that commit's code and fixtures, and runs of an `l4` built from it.
`main` (release 1.7.126) has neither part: there `UNCURED` is an unknown name (`check/unknown-identifier`), and a condition stops at `THE TIME OF THE ACTION` (`parse/unexpected-THE`).

## Part 1: what became of another duty

A new loan may depend on an old default having been put right.
The run notes what became of every duty, permission and ban, and nine words ask for it.

```l4
DECLARE Person IS ONE OF Alice, Bank
DECLARE Act IS ONE OF pay, fine, lend

GIVETH A DEONTIC Person Act
loan MEANS
  (PARTY Alice MUST pay WITHIN 10
   LEST (PARTY Alice MUST fine WITHIN 5))
  RAND (PARTY Bank MAY lend
          PROVIDED NOT UNCURED (PARTY Alice MUST pay))

#TRACE loan AT 0 WITH      -- passed over
  PARTY Bank DOES lend AT 12
#TRACE loan AT 0 WITH      -- FULFILLED
  PARTY Alice DOES fine AT 13
  PARTY Bank DOES lend AT 14
```

### The rules

- B1. A question is one of the words and, in brackets, `PARTY`, who, `MUST`, `MAY` or `SHANT`, and an act.
  It is a `BOOLEAN`, true if any matching duty is in that state.
- B2. "Who" is a name, a bracketed expression, or `_` for anybody.
  The act has one `_` for each of its fields, as in `pay _`; `pay 3` is refused.
  `MUST` also finds duties written with `DO`, and `MUST NOT` is `SHANT`.
  `UNDER LEST` or `UNDER HENCE`, before the closing bracket, keeps only those that began so.
- B3. For a `MUST`, asked from beside it under a `RAND`:

  | The duty                                                                               | `OUTSTANDING` | `PERFORMED` | `EVER FAILED` | `UNCURED` | `REPAIRED` |
  | -------------------------------------------------------------------------------------- | ------------- | ----------- | ------------- | --------- | ---------- |
  | not begun; undone on a side of an `ROR` that lost                                      | no            | no          | no            | no        | no         |
  | open, also on its last day, or late with no event since                                | yes           | no          | no            | no        | no         |
  | open when its `RAND` was breached by another side                                      | stops         | no          | no            | stops     | stops      |
  | done, also on a side that lost later                                                   | no            | yes         | no            | no        | no         |
  | missed; `LEST` open, half done, done even in part by another party, or an unused `MAY` | no            | no          | yes           | yes       | no         |
  | missed; `LEST` done to the end                                                         | no            | no          | yes           | no        | yes        |
  | missed; no `LEST`, or that missed too                                                  | stops         | no          | yes           | stops     | stops      |
  | missed on a side that then lost                                                        | no            | stops       | no            | no        | no         |

  `LEST FULFILLED` counts as done, and so does a kept ban in the `LEST`, whoever it bound.
  A broken one with a `LEST FULFILLED` of its own does not (`UNCURED`); the design record leaves open whether it should.
  Inside the `LEST`, all of which must be done first, `REPAIRED` is never yes.

- B4. A `MAY` is `OUTSTANDING`, then `EXERCISED`, or `LAPSED` after its last day, if any.
  A `SHANT` is `OUTSTANDING`, then `KEPT`, or `VIOLATED`, also once its `LEST` is done.
  On a side that lost, `EXERCISED`, `LAPSED` and `KEPT` stay yes; of a broken ban, `KEPT` and `VIOLATED` stop.
- B5. "Stops" is `eval/user-error`.
  `OUTSTANDING`, `UNCURED` and `REPAIRED` cannot be asked inside a `RAND` or `ROR` decided at an earlier time, here by the breach, even if only the asker's own act shows it.
  After the run, or across an `ROR` still open, they answer no, yes, no of the missed duty, and no of the open one.
  A power to end for cause asks `EVER FAILED` (`termination-beside-a-price.l4`).
- B6. In a `PROVIDED` the question is as at the time of the act; anywhere else it is refused without a time after the bracket, `AS OF 5` or `AS OF (t - 1)`.
  A time not yet reached stops the run.
- B7. A miss counts from the event that shows it, which `WAITUNTIL` can be: due by 10, with the next event on 12, a duty is `OUTSTANDING` as at 11, missed as at 12.
- B8. Events on one day count in the order written.
  The run stops where one event serves the asker and, across a `RAND` or `ROR`, a duty with the act asked about, whoever's.
- B9. Refused (`check/read-refused`): a word of another kind, such as `EVER FAILED` of a `SHANT`; a wrong number of `_`; a kind and act that no duty in the file has (of an imported act, that is answered no).
- B10. Each run has its own notes, listed as `Norm log`, which the directive can ask after it and `RECALL` does not see.
  An `EVALTRACE` that goes on from another stops at a question about a duty of the first.
- B11. The words are not reserved; before a bracket like that of B1 they win, without a word, over a function of the file's own, which `main` calls.

### Who decided, and what it needs

Meng ruled B2's pattern and B7 (2026-09-27); that a miss is cured when the party that missed has done all that its `LEST` leads to (2026-09-28); what is outstanding (2026-10-14); that a lost side is left out of what is outstanding, missed or cured (2026-10-26); one word for each state, and that a lapsed permission repairs nothing (2026-12-26).
Open: whether what a lost side did counts, as in ours (`PERFORMED`, B4).
Claude chose the rest, pending his review.
Ruled and not built: a warning where a question matches duties in two places; and, in B8, that the asker does not see the other act, and goes on.

It needs the sides of a `RAND` and an `ROR` to take the events together, but not [RECORD](../done/STATE-AS-LEDGER-SPEC.md).

When `main` has `UNTIL`: a duty that it lets go answers no to every word.
With `EVERY`: a member that missed under `ONCE ALL HAVE` stays `UNCURED`, though the group's `LEST` was done.

### What it touches

- `explore`, `lts`: ours refuse a file that asks.
- Does a question print as written?

### Known faults

- Where a party is a record the answers are silently wrong: with `alice MEANS Person "Alice"`, what she paid is not `PERFORMED`, and a default she put right stays `UNCURED`, also asked of `PARTY _` (legalese/l4-ide#1594).
- A question by name stops the run while a duty of that act is open whose party is written `alice`, or as a rule's input.
- A question in an imported file stops the run, unless the importing file asks one too (#1595).
- Needless stops: #1450, #1443, #1445, and, after a run, `AS OF` the time of an event that changed nothing (a comment on #1595).
- An answer after `EXPIRES` can be wrong (#1508).
- In a contract that starts itself again nothing is ever `REPAIRED`, as it never ends.

### Tests to take

In `jl4/examples/ok/norm-log/`, not its subfolder: with the questions cut out, all pass `l4 check` on `main` but `read-beside-every.l4` and `read-at-a-barrier-deadline.l4` (`EVERY`) and `repair-in-a-contract-that-repeats.l4` (`UNTIL`).
Every word in every state, as L4 text: "STATES B" in `jl4-core/test/NormLogSpec.hs`.

## Part 2: when the act was done

A payment by day 10 earns a discount, and a later one does not.
`THE TIME OF THE ACTION` in a `PROVIDED` is the time of the act being tried.

```l4
PARTY Buyer MUST pay amount
  PROVIDED IF THE TIME OF THE ACTION <= 10
           THEN amount >= 80
           ELSE amount >= 100
  WITHIN 30
```

On a trace from 0, 80 on day 10 is enough; 80 on day 12 is passed over, and 100 on day 13 then meets the duty.

- B12. It is a `NUMBER` on the clock of the trace, not counted from the day the duty began: on a trace from 100, an act on 105 has 105.
- B13. An act outside the condition does not break a ban either.
- B14. Anywhere but in a `PROVIDED` it is refused (`check/lifecycle-unavailable`), also in a rule that the condition calls: pass it as an input, `PROVIDED early THE TIME OF THE ACTION`.
- B15. `NOW`, `TODAY` and `CURRENTTIME` in a condition are the computer's clock, and are warned of (`lint/now-in-provided`), but not in a rule that it names.

Meng ruled on 2026-09-27 that such a phrase was wanted and that `NOW` is warned of, and on 2026-12-26 its words.
Claude chose B14 and the other two words of B15, pending Meng's review.
It needs nothing that `main` lacks.
The older spelling `THE INSTANT`, still read with a warning, is not to be copied.

When `main` has traces that start on a date: the number is then a day number, about 740,000, so `<= 10` never holds; ours warns (`lint/dated-time-of-the-action`), but not where the 10 has a name or is in another rule.

Tests: `time-of-the-action.l4` in `jl4/examples/ok/` and `the-time-of-the-action-example.l4` in `doc/reference/regulative/`; both also have dated traces.

## The design record

It is [NORM-LOG-SPEC](../todo/NORM-LOG-SPEC.md): §6.1 for the rulings (N1 to N20), §6.5 for the nine words, §6.4 for the time of the act, which it calls `THE INSTANT`.
Not built: counting failures (N13), and the pattern language.
The table of §6.2 is older than the nine words; §7 measures the tree as it was before any of this.
For the user's side: `norm-log-read.md` and `consequences.md` in `doc/reference/regulative/`.
