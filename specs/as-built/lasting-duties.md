# A duty that something is so, from one day to another

Checked against `unstable` 3e958e4345 on 2026-12-29: code, fixtures and runs.
`main` (release 1.7.126) has none: `IMPORT lasting` is `import/module-not-found`.

"The employer shall stay insured."
L4 sees acts, and nobody acts when a policy runs out.
The library `lasting` follows the state.

```l4
IMPORT lasting

insured MEANS
  `lasting duty` WITH
    `liable, whoever acts`     IS Employer
    `what each act changes`    IS `what each act does to the cover`  -- your rule, B1
    `watched from`             IS 0
    `at first it is`           IS `out of order`
    `must be in order from`    IS 10
    `must be in order through` IS 20
    `if it is out of order`    IS `one failure ends the duty`
    `the consequence`          IS BREACH BY Employer BECAUSE "not insured"
```

## The rules

- B1. The author's own rule says of each act `no change`, `out of order`, `in order until changed`, `in order at least through` a day, which never shortens cover, or `in order only through` it, which replaces it.
- B2. A state goes on until a reported act changes it, or its day is over.
- B3. After the last day in order, the state can be put right to the end of the next day, the first without cover.
  If it is not, that day is the failure; any later event shows it.
- B4. The first and the last day are both inside.
  With the period above:

  | What is reported                          | The failure   |
  | ----------------------------------------- | ------------- |
  | nothing                                   | day 10        |
  | cover through 15, new cover on 16 (on 17) | none (day 16) |
  | cover through 19 (through 20)             | day 20 (none) |
  | in order; given up on 9, back on 10 (11)  | none (day 10) |
  | in order; given up on 20 (on 21)          | day 20 (none) |

- B5. From the first day on, the act that puts it out of order is the failure, that day, even if mended the same day.
- B6. The person named is liable, whoever acts.
- B7. `one failure ends the duty`; or `each failure counts`, once it is in order again; or `` `days to put it right` 2 ``, from the first day without (cover through 15: day 18), also past the end of the period.
- B8. The run refuses to answer (`eval/refused`) if the duty begins on another day than `watched from`, if `at first it is` says `no change`, or if dates and numbers are mixed.
- B9. In a term that `EXPIRES`, cover through its last day is enough.
  A penalty already owed is kept when an `UNTIL` ends the contract.

## Who decided, and what it needs

Meng ruled on 2026-12-26 that a library comes before new words, and B2's "reported", B5's "even if" and B6.
Claude chose the rest and every name, pending his review.

Ours needs [`UNTIL ANY PARTY`](until-and-expires.md), `THE JOIN`, `THE ARMING`, `WITHIN 0 OF` a day, `THE TIME OF THE ACTION`, and that a duty begun after its last day fails at once.

## What it touches

- Can one read what is printed of a duty in order? Ours prints the rule that watches it.
- `explore`: ours refuses.

## Known faults

- One payment meets two penalties open at once (legalese/l4-ide#1470).
- With two policies, cancelling one is a failure.
- Cover that begins later than its act hides the gap before it.

## Tests to take

`jl4/examples/ok/lasting-duties.l4`, on numbers, and `doc/reference/libraries/lasting-example.l4`, on dates.
In `jl4-core/test/`, `LastingSpec.hs` runs `golden/lasting-cases.l4`: 258 histories, judged by a second program.

## The design record

[LASTING-DUTIES-SPEC](../todo/LASTING-DUTIES-SPEC.md): §1 the rulings, §2 the meaning.
For users: `doc/reference/libraries/lasting.md`.
