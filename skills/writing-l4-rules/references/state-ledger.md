# The State Ledger — RECORD / COMMIT / ATTEST / RECALL

A regulative contract residuates over a trace of timestamped events (see [regulative.md](regulative.md) for
`MUST`/`MAY`/`SHANT`, `HENCE`/`LEST`, `RAND`/`ROR`, and `#TRACE`). The **state ledger** lets a contract also
_write_ and _read_ facts as it runs: an append-only, event-sourced store (Reader-over-Writer) that shares the
same trace. Constitutive predicates can `RECALL` from it; deontic steps can `RECORD`/`COMMIT` into it.

> **Availability caveat.** `RECALL ALL`, recipient-qualified `RECORD`, and the `HENCE`-block sugar live on the
> **state-ledger line** (PRs #31 / #38) and are available in those builds. A reader on a plain `main` build will
> **not** have them yet — check your build before relying on them.

---

## Two ledgers: own vs official

There are two kinds of store:

- **A party's own ledger** — what a party privately knows / has recorded. Written with `RECORD`, read with
  `RECALL` (own) or `RECALL <party>'s …` (cross-party).
- **The official record** — the shared, world-visible record. Written with `COMMIT` / `ATTEST`, read with
  `RECALL OFFICIAL's …`. `OFFICIAL` is a **case-sensitive all-caps keyword**.

---

## Writing: `RECORD`, `COMMIT`, `ATTEST`

- `RECORD <cell> IS <v>` — append to the **acting party's own** ledger.
- `RECORD <party>'s <cell> IS <v>` — recipient-qualified write into **party q's own** ledger (an
  `ADVISE` write; see below).
- `COMMIT <cell> IS <v>` / `ATTEST <cell> IS <v>` — append to the shared **official record**.
  (`COMMIT`/`ATTEST` always target the official record; there is no party qualifier on them.)

A write can sequence into a continuation (deontic sequencing): `p HENCE RECORD <cell> IS <v> HENCE q` — the write
is a step that then continues. Because `MUST`'s `HENCE` fires on _performance_, a wrapper

```l4
PARTY p MUST <act> WITHIN n HENCE RECORD <cell> IS <v> HENCE onwards LEST onwards
```

makes "doing `<act>` IS the ledger write" — recorded iff `<act>` is actually performed, and _soft_ when `LEST`
routes to a benign continuation rather than `BREACH`.

---

## Reading: `RECALL` (last-write-wins) vs `RECALL ALL` (collect-all)

Plain `RECALL` is **last-write-wins**: it returns only the _latest_ write to a cell, as `MAYBE a` (`NOTHING` if
never written). `RECALL ALL` instead folds **every** write to the cell into a `LIST OF a`, **oldest → newest**
(`[]` if never written). Both come in three address forms — own, `<party>'s`, and `OFFICIAL's`:

| Read                           | Returns                     | Reads from                 |
| ------------------------------ | --------------------------- | -------------------------- |
| `RECALL <cell>`                | `MAYBE a` (latest)          | acting party's own ledger  |
| `RECALL <party>'s <cell>`      | `MAYBE a` (latest)          | a named party's own ledger |
| `RECALL OFFICIAL's <cell>`     | `MAYBE a` (latest)          | the official record        |
| `RECALL ALL <cell>`            | `LIST OF a` (oldest→newest) | acting party's own ledger  |
| `RECALL ALL <party>'s <cell>`  | `LIST OF a` (oldest→newest) | a named party's own ledger |
| `RECALL ALL OFFICIAL's <cell>` | `LIST OF a` (oldest→newest) | the official record        |

```l4
#EVAL LIST (RECORD `seq` IS 1), (RECORD `seq` IS 2), (RECORD `seq` IS 3),
           (sum (RECALL ALL `seq`))     -- 6  (the list [1,2,3], oldest->newest)

-- official record: count and sum every COMMIT, vs last-write-wins for the latest
(count (RECALL ALL OFFICIAL's `rate`))      -- 3
(fromMaybe 0 (RECALL OFFICIAL's `rate`))    -- 110  (plain RECALL = last only)
```

---

## Reading under a time pin, and when a read is evaluated

`EVAL UNDER VALID TIME t e` evaluates `e` as at fact time `t`, and `EVAL AS OF SYSTEM TIME t e` evaluates it against the ledger as it stood at system time `t`.
A `RECORD` made under `EVAL UNDER VALID TIME t` carries `t` as the date from which it is in force.
Two behaviours follow that are easy to miss, because neither gives an error: each returns an answer you may not have expected.
Both need an `unstable` build, like the rest of this page (main 1.6.109 does not parse `RECORD … IS`).

**`RECALL ALL` ignores a valid-time pin.**
Under `EVAL UNDER VALID TIME t`, plain `RECALL` returns the write in force at `t`, but `RECALL ALL` still returns every write to the cell, including writes in force only after `t`.
This is deliberate: `RECALL ALL` is a whole-history read (`jl4-core/src/L4/EvaluateLazy/Machine.hs:6232-6238` on `unstable` `d9bbb37`).
The system-time bound does apply to it: under `EVAL AS OF SYSTEM TIME t`, a write made after `t` is left out of both reads.
To get the value in force on a date, use plain `RECALL` under the pin.

```l4
-- `rate` is 7 from 2023 and 9 from 2024; both reads ask about 1 June 2023
#EVAL LIST (`EVAL UNDER VALID TIME` (DATE_FROM_DMY 1 1 2023) (RECORD `rate` IS 7)),
           (`EVAL UNDER VALID TIME` (DATE_FROM_DMY 1 1 2024) (RECORD `rate` IS 9)),
           (fromMaybe 0 (`EVAL UNDER VALID TIME` (DATE_FROM_DMY 1 6 2023) (RECALL `rate`))),
           (sum (`EVAL UNDER VALID TIME` (DATE_FROM_DMY 1 6 2023) (RECALL ALL `rate`)))
-- LIST 7, 9, 7, 16: RECALL gives the 2023 value; RECALL ALL sums both writes

#EVAL LIST (RECORD `rate` IS 7),
           (count (`EVAL AS OF SYSTEM TIME` (DATE_FROM_DMY 1 1 2020) (RECALL ALL `rate`)))
-- LIST 7, 0: the write was made after 2020, so as of 2020 there is none
```

**A definition with no parameters that reads the ledger is read again once the ledger has changed, and once per temporal scope.**
Within one directive, its first use computes the value, and a later use in the same scope is given that same value only while nothing has been recorded in between.
A use after a write computes it again, and so does a use in a different scope (inside another `EVAL AS OF SYSTEM TIME` or `EVAL UNDER VALID TIME`).
So a definition with no parameters reads the record as a `RECALL` written at the use would (NORM-LOG-SPEC N12, option D; legalese/l4-ide#1237).
A use that is given the answer it already has is still checked as the `RECALL` written at the use would be, so inside the two sides of a `RAND` or an `ROR` it is refused where that is refused, whichever side comes first (legalese/l4-ide#1264).
A bare `RECALL`, which names no owner, reads the record of the party who is acting, so such a definition gives each party its own answer (legalese/l4-ide#1259); `RECALL OFFICIAL's` and `RECALL P's` do not depend on who is acting.
Before that was built, a later use in the same scope got the first answer even after a write, and a parameter was the way to read afresh; `jl4/examples/ok/ledger/record-thunk-once.l4` locks the new behaviour.

```l4
`rate or zero` MEANS fromMaybe 0 (RECALL `rate`)

#EVAL LIST `rate or zero`, (RECORD `rate` IS 7), `rate or zero`
-- LIST 0, 7, 7: the second use reads the ledger again, because the 7 was recorded in between
```

A definition that also records (it holds a `RECORD` or a `COMMIT`) is worked out once, so that its record is made once.

---

## Recipient-qualified `RECORD` (ADVISE)

`RECORD <party>'s <cell> IS <v>` writes into **party q's own** ledger — the symmetric WRITE to the cross-party
read `RECALL <party>'s <cell>`. The acting party performs the write; the value lands in the _recipient's_ ledger,
keyed by the same party key the cross-party `RECALL` reads (provenance source `ADVISE`, which is also the verb the ledger listing prints for it; earlier builds printed `NOTIFY`). This **is** the whole
mechanism — there is no new keyword; "giving notice" is just a recipient-qualified `RECORD`:

```l4
PARTY Landlord MUST `serve notice` WITHIN 14
  HENCE RECORD Tenant's `noticeReceived` IS
          Notice WITH body IS "possession may be recovered on Ground 1" ; ground IS 1
        HENCE PARTY Tenant MUST acknowledge WITHIN 14
```

After this performs, ``RECALL Tenant's `noticeReceived` `` sees a `JUST`; the acting party's own `RECALL` does not.
"Notify the world" is still `COMMIT`/`ATTEST` to `OFFICIAL` (anyone can `RECALL OFFICIAL's …` it); recipient-qualification is a `RECORD`-only feature.

---

## Deontic sequencing and the `HENCE`-block sugar

A `RECORD`/`COMMIT`/`ATTEST` continuation may be given by an **aligned same-column sibling** instead of an
explicit `HENCE` — the sibling is parsed into the preceding write's continuation slot, desugaring to the
**identical right-nested AST** as the flat `HENCE` chain:

```l4
PARTY P MUST serve WITHIN 10
  HENCE RECORD `a` IS TRUE      -- block form: aligned siblings, no repeated HENCE
        RECORD `b` IS FALSE
        PARTY P MUST serve WITHIN 20
-- == HENCE RECORD `a` IS TRUE HENCE RECORD `b` IS FALSE HENCE PARTY P MUST serve WITHIN 20
```

- Reached via **`HENCE` or `LEST`**.
- The block **terminates at the first non-`RECORD` provision** (which may itself be a `RAND`/`ROR` expr — that
  expr becomes the continuation).
- Flat `HENCE` and block siblings **mix freely** in one chain.
- Works for `COMMIT`/`ATTEST` blocks too (`HENCE COMMIT `a`IS … / ATTEST`b` IS …`).

---

## Framings worth knowing (formalization guidance)

- **The trace IS the ledger IS the CSL event stream** — one structure. The deontic graph _residuates_ over it
  (`HENCE`/`LEST`); constitutive predicates _`RECALL`_ from it. A single event can both advance the contract and
  record a fact.
- **Epistemic modals as a thin cap on the ledger.** "Giving notice" = a write into the recipient's epistemic
  state — `RECORD <recipient>'s <cell> IS <v>` (the recipient-qualified `RECORD`, above);
  "notify the world" = `COMMIT` to the official record (anyone can `RECALL OFFICIAL's …` it); "was notified" /
  "is aware that" = a `RECALL <recipient>'s <cell>` projection.
- **Operative vs forensic framing.** Prefer writing the _live_ contract (e.g. a tenancy agreement) authored at
  signing and run forward, with formation-time obligations placed where the parties heed them. A court-facing
  question ("must possession be ordered?") is then a query over the _same_ trace, not a separate after-the-fact
  contract.

---

## Two limits a running tally meets

**A record's stamp is the time the evaluation ran, not the trace's date.**
In a `#TRACE` whose events are dated in May and June 2026, `l4 run` lists every `COMMIT` with `at=` the moment of the run.
Put a date the contract needs inside the recorded value.

**A read on one side of a `RAND` or an `ROR` of a record the other side makes is refused in some orders.**
`l4 check` warns `lint/sibling-ledger-read` on an `ROR` that runs one side after the other (one with a side that can refuse, uses an assumed name or holds an `EVERY … ONCE`) and whose sides read each other's records, and `l4 run` stops with an error when the answer would depend on which side ran first; `doc/reference/regulative/consequences.md`, the list headed "What this does **not** promise", says which orders are refused.
Two copies of one rule joined by `RAND` are each offered every event, so both take the same event and each makes its own record: two records, as Meng ruled on 2026-12-24 (NORM-LOG-SPEC N19, legalese/l4-ide#1252).
A `RECALL ALL` lists both and a count over it counts both; a plain `RECALL` gives the last.
That is the ruling for the two sides of an "and", a `RAND` (or the members of an `EVERY`); over the two alternatives of an `ROR` a `RECALL ALL` of two equal records is still refused (assumed, not ruled), so an `ROR` of charging and booking that calls itself still stops at run time.
`l4 check` warns (`lint/same-rule-on-both-sides`) where the same rule, with the same inputs as written, stands more than once in one chain of `RAND`s and makes a record; to keep the copies apart, number the instances (a charge number in the act) so that each takes only its own, and the warning goes.
That warning does not see a rule that starts itself again through a `HENCE`; another does (`lint/starts-again-beside-open-sides`, legalese/l4-ide#1304): a tally written as a `RAND` of charging, paying and booking that calls itself runs, and counts every record of every copy, and `l4 check` says so.
Entry 5.13 of `source-patterns/05-duties-powers-consequences.md` is a worked tally inside these limits, and its probes in `entry-probes/` show what each shape does.

## Reference files (in the l4-ide repo)

- `jl4/experiments/state-ledger.l4`, `state-ledger-m45.l4` — the ledger ops (RECORD/COMMIT/RECALL).
- `jl4/experiments/housing-act-ground-1-traced.l4`, `housing-act-schedule2-aspect.l4` — the ledger + RAND
  aspect-weaving applied to UK Housing Act 1988 Sch 2 Ground 1.
