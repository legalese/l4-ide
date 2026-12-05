# Multi-Temporal Rule Modeling

Model rules that change over time, and understand the three independent
time axes L4 tracks while doing it.

**Audience:** Advanced legal engineers modeling amendments, effective
dates, or transitional provisions.

**Prerequisites:** Basic L4 knowledge ([Your First L4 File](../getting-started/first-l4-file.md)); some familiarity with dates ([Common Patterns](../getting-started/common-patterns.md) covers the `daydate` library).

**Complete example:** [gst-rate-change-example.l4](gst-rate-change-example.l4)

---

## Why more than one "now"?

Databases have a well-known problem: a row can have both a **transaction
time** (when the system recorded it) and a **valid time** (when the fact
it describes actually held true in the world). A bank might enter a
correction on 15 March for a transfer that happened on 2 March — the
system learned about it on the 15th, but the money moved on the 2nd.
Modeling both is called _bitemporal_ data.

Legal rules need a third axis. A rule isn't just a fact with a valid
time — it's itself a moving target. The GST rate that applied to a sale
depends on **which version of the law was in force**, and that can be
different again from both "when am I asking" and "when did the sale
happen." A tax office auditing a 2019 transaction in 2026 needs:

| Question                                  | L4 calls this           | Reader                                               | Override                        |
| ----------------------------------------- | ----------------------- | ---------------------------------------------------- | ------------------------------- |
| When is this evaluation actually running? | **system time**         | `TODAY` / `NOW`                                      | `EVAL AS OF SYSTEM TIME`        |
| When did/does the fact hold in the world? | **valid time**          | (falls through to `RULES EFFECTIVE DATE`, see below) | `EVAL UNDER VALID TIME`         |
| Which version of the law applies?         | **rule-effective time** | `RULES EFFECTIVE DATE`                               | `EVAL UNDER RULES EFFECTIVE AT` |

Each axis is tracked independently and defaults sensibly when you don't
pin it. The rest of this tutorial builds up the GST example file above
one axis at a time.

---

## Step 1: A rule that depends on its own version

```l4
`GST rate` MEANS
  IF (DATE_SERIAL `RULES EFFECTIVE DATE`) AT LEAST (DATE_SERIAL (Date 1 1 2024))
  THEN 9
  ELSE 7
```

The examples in this tutorial use `Date day month year` throughout. New code
should prefer `YMD year month day`, the ISO 8601-ordered, bounds-checked
constructor from `daydate`: `YMD 2024 1 1` is the same date as
`Date 1 1 2024`, but its big-endian argument order is much harder to
transpose — and unlike `Date`, an out-of-range month or day refuses loudly
instead of rolling. See [the daydate reference](../../reference/libraries/daydate.md).

`RULES EFFECTIVE DATE` is a nullary `DATE` builtin — it doesn't read an
argument, it reads the **rule-effective-time axis** out of the ambient
evaluation context. With nothing pinned, it falls all the way back to
today, so:

```l4
#EVAL `GST rate`
```

evaluates to `9` any time after the 2024-01-01 cutover — which is every
time you'll actually run this file. That's the point: the same
predicate, `GST rate`, means different things depending on what time
axis you evaluate it under. Nothing about its _definition_ changes.

---

## Step 2: Pin the rule-version explicitly

```l4
#EVAL `EVAL UNDER RULES EFFECTIVE AT` (Date 1 6 2023) `GST rate`
-- => 7

#EVAL `EVAL UNDER RULES EFFECTIVE AT` (Date 1 7 2024) `GST rate`
-- => 9
```

`EVAL UNDER RULES EFFECTIVE AT <date> <expr>` evaluates `<expr>` with the
rule-effective-time axis pinned to `<date>`, then restores the previous
context. It's an ordinary function, `DATE -> a -> a` (since 2026-07-29;
it previously took a `DATE_SERIAL` number, and the runtime still
tolerates one), so it composes: it works exactly the same way through a
dependent rule like `GST payable on`:

```l4
#EVAL `EVAL UNDER RULES EFFECTIVE AT` (Date 1 6 2023) (`GST payable on` 1000)
-- => 70

#EVAL `EVAL UNDER RULES EFFECTIVE AT` (Date 1 7 2024) (`GST payable on` 1000)
-- => 90
```

This is rule versioning as ordinary L4, with no special-cased amendment
syntax: one predicate, two rule-versions, two answers.

---

## Step 3: The default — law-time tracks fact-time

What if you _don't_ pin a rule-version, but you do pin the facts to a
particular date?

```l4
#EVAL `EVAL UNDER VALID TIME` (Date 1 6 2019) `GST rate`
-- => 7
```

`RULES EFFECTIVE DATE`'s fallback chain is: **(1)** an explicit
`EVAL UNDER RULES EFFECTIVE AT` pin, if present; else **(2)** the
valid-time axis, if pinned; else **(3)** today. With no rule-version pin
but the facts pinned to 2019, step (2) kicks in: the _old_ law applies.

This is the **presumption against retroactivity**, built into the
default: absent an explicit statement otherwise, the law that governs a
fact is the law that was in force when the fact occurred — not the law
in force when someone later asks about it. Pin the facts to the new
regime instead, and the new rate follows automatically:

```l4
#EVAL `EVAL UNDER VALID TIME` (Date 1 7 2024) `GST rate`
-- => 9
```

---

## Step 4: An explicit rule-version pin overrides fact-time

Sometimes you _do_ want to decouple the two — a transitional provision, a
savings clause, or an audit that asks "what would the old ruling have
said, restated in today's code, about a fact from the new regime?" Nest
the two overrides and the explicit, inner pin wins:

```l4
#EVAL `EVAL UNDER VALID TIME` (Date 1 7 2024)
      (`EVAL UNDER RULES EFFECTIVE AT` (Date 1 6 2019) `GST rate`)
-- => 7
```

Facts are pinned to 2024 (which would default to the new regime), but
the explicit `RULES EFFECTIVE AT` pin overrides that default. This is the
one case where "law-time tracks fact-time" is a **default**, not a law of
nature — an explicit statement always wins.

---

## Step 5: `TODAY` doesn't listen to the other axes

`TODAY` only ever reads the **system-time** axis. It is deliberately
independent of both valid time and rule-effective time:

```l4
#EVAL `EVAL UNDER VALID TIME` (Date 1 6 2019) (DATE_SERIAL TODAY)
#EVAL DATE_SERIAL TODAY
-- both give the same answer
```

This matters in practice: imagine a rule with a 30-day limitations
window computed from `TODAY`. If evaluating a fact from 2019 silently
shifted `TODAY` back to 2019 too, that window would compute against the
wrong wall clock. Keeping `TODAY` pinned to system time — and nothing
else — means "days since filing" style calculations stay correct no
matter which fact or rule-version you're reasoning about at the same
time.

---

## Step 6: Auditing a past evaluation clock

`EVAL AS OF SYSTEM TIME` overrides yet another axis: the evaluation clock
itself. It answers a different question from the other two — not "which
law applies" or "when did the facts hold," but "what would the system
have computed if this had been run back then?" That's the tool for audit
trails and regression snapshots.

There's a subtlety worth internalizing here. `RULES EFFECTIVE DATE`'s
own fallback bottoms out at _today_ when neither the rule-version nor
the valid-time axis is pinned — and "today" is computed the same way
`TODAY` computes it, from system time. So if you override system time
**without** pinning either of the other two axes, that override flows
through to `RULES EFFECTIVE DATE` as well:

```l4
#EVAL `EVAL AS OF SYSTEM TIME` (Date 1 6 2020) `GST rate`
-- => 7
```

No rule-version or valid-time is pinned here, so the fallback resolves
via the (overridden) system clock — 2020-06-01, pre-cutover, hence `7`.
The moment you _do_ pin rule-version or valid-time explicitly (Steps 2–4),
that pin takes priority and the system-time override no longer reaches
`RULES EFFECTIVE DATE` at all. System time only leaks into "which law
applies" through the unpinned fallback path — never past an explicit
statement.

---

## Step 7: Scanning a range of dates

`VALUE AT <date> (GIVEN d YIELD <expr>)` stamps **both** valid-time and
rule-effective-time to `<date>`, then evaluates `<expr>` — handy for
building a day-indexed table of what a rule would say across a
changeover, without threading two separate overrides by hand:

```l4
#EVAL `VALUE AT` (Date 1 6 2023) (GIVEN d YIELD `GST rate`)  -- => 7
#EVAL `VALUE AT` (Date 1 7 2024) (GIVEN d YIELD `GST rate`)  -- => 9
```

Separately, `EVER BETWEEN` / `ALWAYS BETWEEN` and `WHEN LAST` /
`WHEN NEXT` are general-purpose date-range search builtins — they scan a
range for a predicate of `DATE` and don't touch the rule-version
machinery at all. Shown here on a plain `is weekend` check:

```l4
`weekend?` d MEANS `is weekend` (DATE_SERIAL d)

#EVAL `EVER BETWEEN` (Date 5 1 2024) (Date 7 1 2024) `weekend?`    -- TRUE
#EVAL `ALWAYS BETWEEN` (Date 6 1 2024) (Date 7 1 2024) `weekend?`  -- TRUE
#EVAL `WHEN LAST` (Date 10 1 2024) `weekend?`  -- JUST OF (DATE OF 7, 1, 2024)
#EVAL `WHEN NEXT` (Date 10 1 2024) `weekend?`  -- JUST OF (DATE OF 13, 1, 2024)
```

Note `WHEN LAST`/`WHEN NEXT` return a `MAYBE DATE` (`JUST OF ...`), since
a bounded search can fail to find a match and return `NOTHING`.

---

## Mental Model Cheat Sheet

| Axis                | Answers                             | Reads via                             | Override                        | Independent of                  |
| ------------------- | ----------------------------------- | ------------------------------------- | ------------------------------- | ------------------------------- |
| System time         | "When is this evaluation running?"  | `TODAY` / `NOW`                       | `EVAL AS OF SYSTEM TIME`        | Valid time, rule-effective time |
| Valid time          | "When did the facts hold?"          | (via `RULES EFFECTIVE DATE` fallback) | `EVAL UNDER VALID TIME`         | System time                     |
| Rule-effective time | "Which version of the law applies?" | `RULES EFFECTIVE DATE`                | `EVAL UNDER RULES EFFECTIVE AT` | — (top of the fallback chain)   |

Fallback order for `RULES EFFECTIVE DATE`, most specific first: **explicit
rule-version pin → valid-time pin → today (via system time)**.

---

## Common Mistakes

### Assuming a valid-time override changes `TODAY`

```l4
-- ❌ Wrong assumption: TODAY shifts to match
#EVAL `EVAL UNDER VALID TIME` (Date 1 1 2000) (DATE_SERIAL TODAY)
-- Actually returns the REAL today — TODAY never reads valid time.
```

### Forgetting that an unpinned rule-version still listens to system time

```l4
-- If you only override system time, and pin NEITHER rule-version NOR
-- valid-time, RULES EFFECTIVE DATE's fallback follows the overridden
-- system clock too — it's not fully independent of system time, only
-- of an *explicit* rule-version/valid-time pin.
```

### Expecting `WHEN LAST`/`WHEN NEXT` to return a bare `DATE`

```l4
-- These return MAYBE DATE (JUST OF ... / NOTHING), not DATE directly,
-- since the search is bounded and can fail to find a match.
```

---

## What You Learned

- L4 tracks (at least) three independent time axes: system time, valid
  time, and rule-effective time — an extension of the classic bitemporal
  (transaction-time/valid-time) model with a third, law-version axis.
- `RULES EFFECTIVE DATE` implements the presumption against retroactivity
  by default: absent an explicit pin, the law that applies tracks the
  facts' valid time, falling back further to today.
- `EVAL UNDER RULES EFFECTIVE AT`, `EVAL UNDER VALID TIME`, and
  `EVAL AS OF SYSTEM TIME` are ordinary composable overrides
  (`DATE -> a -> a` since 2026-07-29), and an explicit inner pin always
  wins over an outer or ambient default.
- `TODAY` is pinned to system time only — it's the one thing an
  unpinned-fallback system-time override can still reach, but an
  explicit rule-version/valid-time pin cannot touch it at all.
- `VALUE AT`, `EVER`/`ALWAYS BETWEEN`, and `WHEN LAST`/`WHEN NEXT` give
  you day-indexed evaluation and date-range search without hand-threading
  overrides.

---

## Current Limitations

This tutorial covers what's implemented and demonstrated today. A few
related ideas are still design-stage, not shipped:

- A fourth axis, **rules-encoded time** (`EVAL UNDER RULES ENCODED AT`,
  tracking when the _L4 encoding itself_ was drafted, as distinct from
  when the law it encodes took legal effect), exists as a builtin but
  has no worked examples yet.
- Git-commit-based retroactive tooling (checking out the rule text as it
  existed at a past commit) was considered and explicitly **not**
  pursued in-language — see
  [`TEMPORAL-RULE-VERSION-DESIGN.md`](../../../specs/todo/TEMPORAL-RULE-VERSION-DESIGN.md)
  for the reasoning. Encoding-history counterfactuals are planned as a
  separate `l4 diff-eval` driver-level tool instead.
- `@effective` / `@repealed` decorator syntax for declaring an amendment
  directly on a rule (rather than composing `EVAL UNDER RULES EFFECTIVE
AT` by hand) is planned but not yet implemented.

---

## Next Steps

- [`TEMPORAL-RULE-VERSION-DESIGN.md`](../../../specs/todo/TEMPORAL-RULE-VERSION-DESIGN.md) — the full design rationale and decision log behind this feature, for readers who want the "why" in depth.
- [Common Patterns](../getting-started/common-patterns.md) — the `daydate` library used alongside these builtins in the example.
- [Encoding Legislation](../getting-started/encoding-legislation.md) — general technique for translating legal text into L4, if you haven't already.

---

## Facts that change: the ledger

Everything above moves the **rule** through time. The GST rate is a rule with
versions, and `EVAL UNDER VALID TIME` is used to ask which version governs a
transaction that happened on a given day.

That leaves the other half. A **fact** also has a history — a person was not a
citizen, then was, then renounced — and a rule that asks "was this true on that
date?" needs to read the fact as it stood, not as it stands. Facts with a
history live in the ledger:

```l4
-- a write under a valid time carries a valid-from stamp
`EVAL UNDER VALID TIME` (Date 12 3 1995) (RECORD `is a British citizen` IS TRUE)

-- a read under a valid time selects the entry whose interval covers that day
fromMaybe FALSE (`EVAL UNDER VALID TIME` (Date 1 6 2004) (RECALL `is a British citizen`))
```

Four things worth knowing before you reach for it:

- **One directive is one ledger.** Writes and the reads that depend on them
  must share a single `#EVAL`, usually as a `LIST` whose elements evaluate
  left to right.
- **Before the first entry the answer is `NOTHING`, not `FALSE`.** "We have no
  record" and "we have a record saying no" are different, and the ledger keeps
  them different. `fromMaybe FALSE` is how you decide to collapse them.
- **A plain `RECORD`, with no valid time in scope, is stamped with the
  transaction day.** A read at an earlier valid time will not see it. If a
  fact began before today, say so when you write it.
- **The `Ledger:` block shows each recorded value worked out in full**, as of
  the time it was written. Working a value out for display has a budget of
  its own; a value that would take longer shows
  `<could not be evaluated: showing this value took more than … steps>` in
  its place, and the run still finishes. The value itself, and the answer
  the directive gave, are not affected.
  The count that `--max-steps` sets does not apply to it. A time or memory
  limit (`--eval-timeout`, `--max-eval-memory-mb`) does, counted from the
  start of the directive and checked every few thousand steps: once it has
  run out, a value still being worked out when it is next checked shows the
  limit in its place, while a quicker one may still show, and running out
  while a value is shown does not stop the run.

### Both axes at once

Rules move and facts move, and a provision can involve both at once. The
companion file [`bna-adoption-two-axes.l4`](./bna-adoption-two-axes.l4) works
this through on British Nationality Act 1981 s 1(5A), which says the
requirements must be met "on the date on which the order is made or the
Convention adoption is effected" — and which was itself substituted in 2003
and amended on 30 December 2005, when "or in a designated territory" was
inserted into limb (b).

**The section fixes one axis and not the other, and the difference matters.**
"On the date on which the order is made" is an instruction about _facts_: read
them as they stood that day. It says nothing about which version of the _text_
to apply. That second choice is governed by commencement and by the
presumption against retrospectivity, and it is made outside the section.

So the general form leaves the text's date free, and the readings are named:

```l4
GIVEN `the day of the order` IS A DATE
      `the version of the text` IS A DATE
GIVETH A BOOLEAN
`the requirements are met, on the facts at` `the day of the order` `under the text at` `the version of the text` MEANS
    `EVAL UNDER VALID TIME` `the day of the order`
        (`EVAL UNDER RULES EFFECTIVE AT` `the version of the text` `1(5A) — the requirements are met`)
```

Pin the text to the day of the order and you have the **prospective** reading:
the status crystallises then, under the text then in force. Pin it to the day
the question is asked and you have the **retrospective** reading: s 1(5) is a
standing provision, so today's text applied to the historic facts would make
the child a citizen "as from the date on which the order is made" — backdated.

Case 9 is the scenario where they disagree: a Convention adoption in 2004 by
adopters habitually resident in a designated territory. Prospective, it fails
forever. Retrospective, the 2005 amendment makes the child a citizen from
2004, two years before anyone could have known. **The axes do not decide
which is right.** They make the disagreement visible and force the choice to
be stated, which is the argument for keeping them apart — a single "as at"
date hides it.

One more turn, and it is the one that makes the example concrete. "Designated
territory" is not "any British overseas territory". Section 50(1) defines it as
a qualifying territory (or the Sovereign Base Areas) _"which is designated by
Her Majesty by Order in Council under subsection (14)"_, and s 50(14) permits
designation only where the 1993 Hague Intercountry Adoption Convention is in
force there. The HCCH status table records exactly one United Kingdom
territorial extension of that Convention — the Isle of Man, which s 50(1)
already folds into "the United Kingdom" and which needs no designation. No
British overseas territory appears. So on the record reached, the set of
designated territories in December 2005 was **empty**, and the words F16
inserted had no territory to bite on.

The file therefore splits what one Boolean would fuse — _where_ the adopters
are habitually resident, and _whether that place was designated_. Case 10 runs
the world as the record has it and every answer is `FALSE`, on both readings,
at every date. The retrospectivity question stays real and becomes moot, and
would stop being moot the day a designation is made. That is a conclusion the
encoding produces rather than asserts, which is the point.

Its other eight cases are worth reading for the valid-time axis alone: an
adopter naturalised two years _after_ the order (not met, though a plain
Boolean field would say met), one naturalised _on_ the day (met — the interval
start is inclusive), citizenship held and then renounced before the order (not
met, which a single Boolean cannot express at all), and the joint-adoption
limbs, where (a) wants one of the adopters and (b) wants both.
