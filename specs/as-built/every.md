# `EVERY`: one duty for each member of a group, and how to narrow the group

Checked against `unstable` 3e958e4345 on 2026-12-29: that commit's code and fixtures, and runs of an `l4` built from it.
`main` (release 1.7.126) has none of it: there `EVERY` is an ordinary name, and `EVERY t IN tenants` stops at `IN` (`parse/unexpected-IN`).
Fixtures are under `jl4/examples/`; those named without a folder are in `ok/every/`.
The user page is [EVERY](../../doc/reference/regulative/EVERY.md).

## Part 1: one duty for each member

`EVERY t IN tenants MUST sign` puts the same duty on each party in a list.
A line after it says whether what follows runs once, when all have acted (`ONCE ALL HAVE`, "joint" here), or for each member who acts (`UPON EACH`, "separate").
On `main` a `RAND` takes no `HENCE`, so nothing says "once both have signed".

```l4
DECLARE Actor  IS ONE OF Landlord, Alice, Bob
DECLARE Action IS ONE OF sign, deliver, refund
tenants MEANS LIST Alice, Bob

GIVETH A DEONTIC Actor Action
lease MEANS
  EVERY t IN tenants
    MUST sign WITHIN 14
    ONCE ALL HAVE
    HENCE (PARTY Landlord MUST deliver WITHIN 5)
    LEST  (PARTY Landlord MUST refund WITHIN 3)

#TRACE lease AT 0 WITH      -- owed: deliver, by 14
  PARTY Bob DOES sign AT 1
  PARTY Alice DOES sign AT 9
#TRACE lease AT 0 WITH      -- owed: refund, by 17
  PARTY Alice DOES sign AT 1
  WAITUNTIL 15
```

With `UPON EACH` the first trace is a breach: a delivery was due by 6.

### The rules for the group

- B1. Wherever a `PARTY` duty may stand, in this order:

  ```text
  EVERY [Constructor] name [IN list] [WHO condition | WHOSE condition]
    MUST | SHANT | MAY | DO  act  [PROVIDED condition]  [WITHIN days]
    [ONCE ALL HAVE | UPON EACH  [WITHIN days]]
    [HENCE …] [LEST …]
  ```

  The third line must stand to the right of `EVERY`, or it does not parse (`not-ok/tc/every-join-misindented*.l4`).

- B2. `IN` takes a list of the party type (`check/type-mismatch`; `not-ok/tc/every-roll-not-list.l4`).
  `EVERY Tenant t IN everyone` takes only the values built by the constructor `Tenant` (`run-in.l4`).
  A single word is the name: `EVERY Tenant IN everyone` silently binds the landlord too.
  Without `IN`, `l4 check` passes and a run stops (`eval/user-error`), even over a plain enumeration.
- B3. The list and the condition are read once, when the duty begins.
  The name stands for the member in the condition, the act, its `PROVIDED` and its `WITHIN`; where names clash, it counts as a rule's input does.
  It means nothing in the list, nor in the `WITHIN` of the `ONCE` or `UPON` line (`check/unknown-identifier`; `not-ok/tc/every-roll-mentions-member.l4`): a definition of that name is read there, silently.
- B4. With neither line there is one duty for each member, and every failure is named (`run-modals.l4`, case 1).
  An act counts only for the member who does it (`every-rebinds-variable.l4`).
- B5. A `HENCE` or a `LEST` needs `ONCE ALL HAVE` or `UPON EACH` before it, with no default (`check/continuation-without-join`); and those need an `EVERY` (`check/join-without-every`).
- B6. Joint: the `HENCE` runs once, when the last member is done; its days count from then, and only what happens later counts for it (`run-barrier.l4`).
  Of two acts on one day, the later in the history is the last (`run-tie.l4`).
  Under `SHANT` a member is done when the window ends.
- B7. A joint group fails with the first member to fail, in time and not in the list: on a missed deadline, or at a forbidden act.
  The `LEST` then runs once, its days from that day, and the other members are let go.
  Without a `LEST`, the breach is dated by that member and names all who fail, later too, in list order (`run-blame.l4`, cases 1 to 3).
  A plain `LEST BREACH` names nobody.

  ```l4
  -- Carol has until 14, Bob until 5, and neither signs: refund due by 8
  EVERY p IN LIST Carol, Bob MUST sign WITHIN days p
    ONCE ALL HAVE LEST (PARTY Landlord MUST refund WITHIN 3)
  -- without the LEST: a breach at Bob's 5, naming Carol, then Bob
  ```

- B8. Under `MAY`, the first permission to run out unused ends a joint group: its `LEST` runs from that day; without one the answer is `FULFILLED`, and no `HENCE` runs (`run-modals.l4`, case 2).
- B9. A joint `HENCE` or `LEST` cannot name the member, even where the file defines that name too: a run stops (`eval/user-error`; `run-barrier.l4`, last trace).
  Nor has it the names that the act binds: after `MUST pay n`, a `HENCE` with `MUST receipt n` takes any sum (`ok/hence-after-kept-prohibition.l4`).
- B10. Separate: each member has a `HENCE` and a `LEST` with days of their own, and both can name the member (`run-fork.l4`).
  A failure does not end the others' duties.
  One act answers every copy it fits: one delivery after both signatures is enough.
- B11. A `WITHIN` on the `ONCE` or `UPON` line is each member's deadline if the act has none.
  If the act has one too, a joint group ends once an event is later than the group's day and somebody is not done (`run-group-deadline.l4`).
  Under `MUST` and `DO` it fails, each member's deadline being the earlier of the two; `MAY` is as in B8; under `SHANT` it fails, though nobody broke the ban.
- B12. With nobody in the group, a joint `HENCE` runs at once, its days from the start; otherwise the answer is `FULFILLED` (`run-in.l4`, case 10).
- B13. A member listed twice has two duties: one act does both, but starts two `HENCE`s under `UPON EACH`, and a failure is named twice.
- B14. In a `HENCE`, an `EVERY` begins when the `HENCE` does (`run-modals.l4`, case 6); under `UPON EACH` it can name the outer member.
  In a `RAND` or `ROR` a group is one side, lost when the group fails.
  How sides run together is being redesigned (legalese/l4-ide#1563, #1554); today one signature can count in two groups, and an `ROR` drops a lost side while another is open.
- B15. `EVERY`, `HAVE`, `ONCE`, `UPON`, `WHO` and `WHOSE` become reserved; `EACH` does not.

### When `main` has …

- a breach with several failures (B4, B7, B13).
  `main` names one, and of two shown by one event the left one; a group should name the first to fail.
- [windows and dates](windows-and-dated-traces.md): the `ONCE` or `UPON` line takes no `AFTER`, `BEFORE`, `OF THE JOIN` or `OF THE DEADLINE`.
- a plain `LEST BREACH` that names the party, as on `unstable`: in a separate group, the member.

### Who decided, and what it needs

Meng ruled B5, `UPON EACH`, the constructor before the name, the group fixed at the start, and days from the last act and the missed deadline (2026-09-07); `IN` (2026-09-08); every failure named, repeats kept (2026-09-15); the window's end in B6, `MUST` in B11, and B12 (2026-09-21).
He also ruled a note for an empty joint group; it is not built.
Assumed, not ruled: in B6 two acts on one day, in B7 letting the others go, in B11 `MAY`, `SHANT` and who is named.
The record names nobody for the stops in B2 and B9, B8 and B13.
It needs nothing else that `main` lacks.

### What it touches

- `lts`, drawings, `export bpmn`, `render`: can a reader tell joint from separate?
- Does a half-done group go on in a later `EVALTRACE`? Ours does (`ok/rand-final/two-calls.l4`).

### Known faults

- `UPON EACH WITHIN` does nothing where the act has a `WITHIN` (legalese/l4-ide#1570); the user page says both that it bounds the whole and that it is not enforced.
- B11 under `SHANT` is a breach that names nobody (#1583).
- Only a run finds B2's missing `IN` and B9's name (#1572).
- `render` writes joint and separate alike (#1492); other tools: #1178, #1225, #1331, #1445, #1457, #1501.
- Do not copy: without `IN`, `WHO elem t tenants` supplies the list (`run-roll.l4`); Meng deprecated it on 2026-09-08.

### Tests to take

These use nothing else that `main` lacks: `run-{barrier,fork,in,modals,tie}.l4`, `every-rebinds-variable.l4`, `run-blame.l4` but case 5, `run-group-deadline.l4` but cases 8 and 9, `run-in-step.l4` but case 3, and `not-ok/tc/every-*.l4`.
Only after #1572 is settled, for they must pass `l4 check` without `IN`: `nested.l4`, `rand.l4`, `once-within.l4`.
Five of the `not-ok` files lack it too.

## Part 2: narrowing the group, `WHO` and `WHOSE`

`WHO` keeps only the members for whom a condition is true.
`WHOSE` is the same condition with the member's name left out.

```l4
EVERY Tenant t IN everyone
  WHO t's arrears AT LEAST 1000     -- or: WHOSE arrears AT LEAST 1000
  MUST pay WITHIN 7
```

With Alice 1200 in arrears and Bob 0, only Alice must pay.

### The rules for the condition

- B16. `WHO` takes any `BOOLEAN` expression in which the name stands for the member (`check/type-mismatch`; `who-filter.l4`, `not-ok/tc/every-filter-not-boolean.l4`).
  There is one `WHO` or one `WHOSE`, after `IN`.
- B17. The constructor is tested first, so `EVERY Tenant t IN everyone WHO t's arrears …` never asks a landlord for arrears.
  Without the constructor, that run stops at the landlord (`eval/non-exhaustive-patterns`).
- B18. If nobody passes, B12 applies.
- B19. `WHOSE` is split at each `AND` and `OR` (and `...` and `..`), and the first word of each part is read as a field of the member (`whose.l4`).
  Every other word means what it means elsewhere: in `WHOSE arrears AT LEAST deposit`, `deposit` is what the file defines by that name, or an error, though the member has such a field.

  ```l4
  WHOSE late                                      -- a BOOLEAN field
  WHOSE arrears PLUS 1 AT LEAST limit AND late
  WHOSE arrears AT LEAST t's deposit
  WHOSE t's arrears AT LEAST 1000                 -- a part that begins with a 's is left as it is
  ```

- B20. `WHOSE` refuses three things, each with a fixture `not-ok/tc/whose-*.l4`:
  an `EVERY` with no constructor, even where the party type is a single record (`check/whose-without-cast`);
  a first word that is not a stored field of that constructor (`check/whose-not-a-field`);
  and a part that begins with anything but a name, such as `NOT`, a number, `IF`, or a function before its input (`check/whose-operand-not-bare`).
  Brackets make no difference, though the message says that they are refused.
  In `WHOSE late IMPLIES …`, only `late` is read as a field.
  Two more follow: what stands after `UNLESS`, which is read as `AND NOT`; and `WHOSE address's city …`, where `address` is the member's field (`check/type-mismatch`).

### Who decided, and what it needs, for the condition

Meng ruled that `WHO` takes a full condition and is the only such word (2026-09-07), and later added `WHOSE`, by the place of the word (2026-09-21: "okay, do the WHOSE a, so we don't have to do all the E1, E2, E3; we can add that later").
The record names nobody for B17 and for the three refusals.
It needs Part 1 and nothing else.
When `main` has inputs under a heading: an entry of the list, or a condition, that waits for one nobody supplied stops the run (`cast-unknown.l4`).

### What the condition touches

- Printer: a rule printed after checking has `WHOSE t's arrears …`; does that read back as the same rule?
- Editor: does hovering over `arrears` find the field?

### Known faults of the condition

- `WHOSE late` is refused where `late` is a computed field, though `WHO t's late` works. Computed fields are why Meng proposed the word (§13.6).
- ``WHOSE arrears `is large` ``, a phrase defined in the file, is refused as not beginning with a field.

Both are legalese/l4-ide#1571.

### Tests to take for the condition

These use nothing else that `main` lacks: `who-filter.l4` (its second rule has no `IN`, see #1572), `whose.l4`, `not-ok/tc/whose-not-a-field.l4`, `not-ok/tc/whose-without-cast.l4`, `not-ok/tc/whose-operand-not-bare.l4`, `not-ok/tc/every-filter-not-boolean.l4`, `doc/reference/regulative/whose-example.l4`.

## The design record

It is [EVERY-EACH-QUANTIFIER-SPEC](../todo/EVERY-EACH-QUANTIFIER-SPEC.md), which calls joint "barrier", separate "fork", the list "roll" and the constructor "cast", as our messages do.

- Words and rulings: §2.4, §2.5, §2.6. Until 2026-09-07 it had two words, `EVERY` for joint and `EACH` for separate; §2.2.6, §7, §9 and §12 still write that, and their examples are not L4 as built.
- Meaning: §3. Who is blamed: §6.1. The list: §11.0, §11.0.2, §13.5. What was built in September: §11.0.1; since then the members take the events together, one event at a time.
- `WHO` and `WHOSE`: §2.5 (R-Q4), §13.6.1; the rest of §13.6 is the argument before the ruling.
- Ruled and not built: `NO Tenant t MAY …` (§2.2.3), counts and sums (§2.2.7; `SOME` is reserved for them already), and letting a member go or join during a run (§13.4). Sketches only: §6.2, §13.2, §13.3.
