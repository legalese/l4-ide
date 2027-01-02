# Deadlines and consequences

A regulative rule says who must, may or must not act (see [PARTY, MUST, MAY, SHANT](PARTY.md)). This page covers the rest of the rule: the window in which the party acts (`WITHIN` and `BEFORE` here, `AFTER` on [its own page](AFTER.md)), what follows (`HENCE`, `LEST`), how the action is matched (`PROVIDED`, action patterns, and the deprecated `EXACTLY`), the end states (`FULFILLED`, `BREACH`), and rules that run side by side (`RAND`, `ROR`).

```text
PARTY party
MUST action PROVIDED condition
[AFTER opening]
WITHIN deadline          -- or BEFORE date
HENCE rule-if-complied
LEST rule-if-not
```

**Example files:** [deontic-example.l4](deontic-example.l4), [within-example.l4](within-example.l4)

## WITHIN

`WITHIN` gives the time the party has to act, as a NUMBER on the same timeline as the events in a `#TRACE`: the window's **closing edge**.
The timeline has no fixed unit: days, hours or business days all work, as long as the deadlines and the event times use the same one.
The window's **opening edge**, `AFTER`, has [its own page](AFTER.md); the closing edge's absolute form, `BEFORE date`, is [below](#before).

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF `confirm order`, deliver

GIVETH A DEONTIC Party Action
`order and delivery` MEANS
  PARTY Buyer
  MUST `confirm order`
  WITHIN 30
  HENCE
    PARTY Seller
    MUST deliver
    WITHIN 5
    HENCE FULFILLED
    LEST BREACH BY Seller BECAUSE "late delivery"

#TRACE `order and delivery` AT 0 WITH
  PARTY Buyer DOES `confirm order` AT 10
  PARTY Seller DOES deliver AT 14
```

- A plain deadline counts from the moment its rule becomes active: from the start time for the first rule, from the event that completed the rule before it for a rule after `HENCE`, and from the moment the rule before it failed (its missed deadline) for a rule after `LEST`, not from the later event that brought the failure to light. Above, the buyer confirms at 10, so the seller must deliver by 15. [When the next clock starts](#when-the-next-clock-starts) has the `LEST` case.
- To count from something else, anchor the deadline with `OF` ([below](#anchoring-a-deadline-with-of)), or name a date with [`BEFORE`](#before).
- As events are read, the time left shrinks: after an event at 12, what was `WITHIN 14` from 0 has 2 left.
- A rule without `WITHIN` (or [`BEFORE`](#before)) has no deadline.
  It waits for its action however long it takes, and time alone never takes it to `LEST`.
  So a `LEST` on a `MUST`, `DO` or `MAY` with no deadline can never be reached, and `l4 check` and the editor warn about it ([A LEST that can never be reached](../errors/README.md#lint-lest-without-deadline)): add a `WITHIN`, or remove the `LEST`.
  A `MUST NOT` (or `SHANT`) is not warned about, because its `LEST` follows the forbidden act, deadline or not.
  Under [`EVERY`](EVERY.md), a `WITHIN` on the `ONCE` or `UPON EACH` line is a deadline too.
- L4 finds that a deadline has passed when it reads an event, or a `WAITUNTIL` (see [EVENT](EVENT.md)), with a later time. That event only shows that time has moved on: it is offered in turn to the rule that follows, so a late payment that is the first thing recorded can still discharge the `LEST` reparation it was written for.
- An event exactly at the deadline is in time.
- When one event is past several windows in a chain, a first chance, a second, a third, it is offered to each in turn until it reaches the first whose window is still open, and that is the rule it performs or fails.
- An event very many windows past a deadline costs work for each window it passes.
  A rule that names itself after `LEST` with `WITHIN 1` answers an event 500,000 windows late in seconds, using about 200 MB, and stops with a [stack overflow error](../errors/README.md#infinite-loop-detected) for one 1,000,000 windows late.
  If the rule names itself on both sides of a `RAND` or an `ROR` after `LEST`, the work doubles with each window: an event 18 windows late takes seconds and one 22 windows late takes tens of seconds, and both stop at the limit on steps ([It took more than so many steps](../errors/README.md#it-took-more-than-so-many-steps)) at about 26 windows, after about a minute and 1.5 to 2 GB of memory on a busy machine.
  Choose a unit of time that keeps the count of windows small: far below a million for the first rule, and under about twenty for the second.
- A rule that names itself after `LEST`, or a prohibition that names itself after `HENCE`, with a window that is never open, `WITHIN 0` or a negative `WITHIN` that is worked out (one written out is a check error), never reaches an open window.
  L4 stops it with an error that begins "A chain of HENCE or LEST continuations has stalled" and gives the time of the event, not the name of the rule.
- A rule whose `WITHIN` computes below zero was past its deadline when it became active. It fails at that moment, not before it existed, and the rule that follows counts from there.

### Anchoring a deadline with OF

```l4
PARTY ...
MUST action
[AFTER opening [OF anchor]]
WITHIN duration [OF anchor]
```

The duration is a `NUMBER` of clock units — the same units the trace's timestamps use (days, if the trace is stamped in days). Written alone, it counts from where the language puts it: an obligation at the top level counts from when it was entered; an obligation under a `HENCE` counts from the moment the previous obligation was completed; an obligation under a `LEST` counts from the moment the previous obligation _failed_ — its missed deadline for a `MUST`, `DO` or `MAY`, the forbidden act itself for a `SHANT` (the [When the next clock starts](#when-the-next-clock-starts) has the rule in full).

The duration can be anchored with `OF`, and then the deadline is **absolute**: the anchor's instant plus the duration, whatever the clock read when the obligation was entered. The anchor is one of:

| Anchor            | Names                                                                                           |
| ----------------- | ----------------------------------------------------------------------------------------------- |
| `OF THE JOIN`     | the instant the enclosing obligation's `HENCE` fired (under `HENCE` this is the default, named) |
| `OF THE DEADLINE` | the enclosing obligation's deadline (its `WITHIN`)                                              |
| `OF THE ARMING`   | the instant the enclosing obligation was entered — under a `LEST`, the failure it repairs       |
| `OF expression`   | an instant: a `NUMBER` on the trace's clock, or a `DATE`                                        |

"The enclosing obligation" is the one whose `HENCE` or `LEST` this obligation is the continuation of — the one it is attached to when it runs. Usually that is the obligation it is written under; but a continuation can also arrive as a value (a rule with `GIVEN k IS A DEONTIC …` that ends `HENCE k`, or a `WHERE` local), and then the anchors name the obligation it is handed to, not the one it was written under — also when the value is one operand of a `RAND` or `ROR` there. It is the _nearest_ enclosing obligation: two levels down, `THE ARMING` is the middle obligation's arming, not the outermost rule's, so "within 10 days of this agreement" (below) works from one level down, where the phrase is written.

An obligation is _entered_ at the instant its plain `WITHIN` counts from: at the top level, when the trace begins; under a `HENCE`, at the act (or, after a kept prohibition, at the end of its window); under a `LEST`, at the failure — so `THE ARMING` read from inside a reparation's own `HENCE` or `LEST` is the missed deadline (or the forbidden act), not the later event that revealed it (`jl4/examples/ok/every/run-lest.l4` §10).

For a `MUST`, `DO` or `MAY`, the join is the act that completed it. For a prohibition (`SHANT`) that was kept, the join is the end of its window: the prohibition was discharged at its deadline, so its `HENCE` counts from there and `THE JOIN` names that instant, whenever the next event happens to come along. (The machine still only _learns_ it was kept at the first event after the deadline; that event is offered to the `HENCE`.) A prohibition that was broken has a join too: under its `LEST`, `THE JOIN` is the act that broke it, the same instant an unanchored `WITHIN` there counts from. Under the `LEST` of a `MUST`, `DO` or `MAY` nothing joined, and `THE JOIN` is refused.

`THE` is a keyword; `JOIN`, `DEADLINE` and `ARMING` are matched by spelling after it and are not reserved, so a program may still name a value `DEADLINE`.
But `THE DEADLINE` is then always the lifecycle position, never that value: write the value as `DEADLINE`, without `THE`.
Before 2026-10-24 the `THE` was an optional article, and `WITH start IS THE DEADLINE` passed the program's own value; since then it passes the enclosing obligation's deadline, and the checker warns wherever `THE` is written before a noun that the program also defines as a value.
A type of that spelling (`DECLARE DEADLINE IS ONE OF …`) draws no warning: it is not a value, so `DEADLINE` without `THE` would not pass it either.
The warning names the value that `THE DEADLINE` hides, and says to write `DEADLINE` without `THE` to reach it.
When the program defines the value itself, renaming it also silences the warning; when the value comes from an `IMPORT`, the only remedy offered is to drop `THE`, because the module that defines it may not be yours to change.
`jl4-service` goes further and refuses to deploy a module that draws this warning, naming the hidden value: a deployment publishes answers, and this is the one spelling whose answer can change with no error.
The three are also ordinary values, usable anywhere a number is: [below](#the-anchor-words-as-values).

Inside the duration, `OF` is always the anchor — everywhere in it, not only at the front — so `WITHIN f OF x` means `f` anchored at `x`, and so does an `OF` inside an `IF` branch, an operator's operand or a `WHERE` in the duration. To apply a function there, bracket the call (`WITHIN (f OF x) OF THE JOIN`) or juxtapose its arguments (`WITHIN f x OF THE JOIN`); the checker's message says so when the duration turns out to be a function.

Beside an `AFTER`, a bare `WITHIN` counts from the instant the window **opened**: `AFTER 3 WITHIN 30` is the window `[a+3, a+33]`, the cooling-off sentence. To measure both edges from one anchor — _not less than 3 nor more than 30 days after delivery_, `[a+3, a+30]` — name the anchor on the closing edge: `AFTER 3 WITHIN 30 OF THE JOIN`. The [AFTER](AFTER.md) page has the two readings and what an act before the window opens does. A `WITHIN` takes a duration, never a date: `WITHIN (YMD 2026 6 30)` is a check error that names `BEFORE`.

### The anchor words as values

`THE JOIN`, `THE DEADLINE` and `THE ARMING` are not only anchors.
Each is a `NUMBER`, the instant on the trace's clock that the position had, and can be used wherever a number can: in arithmetic, as an argument to a function, in a `PROVIDED`, in a `RECORD`.

```l4
HENCE (PARTY Landlord MUST deliver WITHIN 0 OF (THE JOIN PLUS 5))
HENCE `refund within 30 of` THE JOIN
LEST  (PARTY Tenant MUST cure WITHIN 0 OF (THE DEADLINE PLUS 5))
```

The first says _by five days after the join_, which is the same deadline as `WITHIN 5 OF THE JOIN`.
Written without the brackets, `WITHIN 0 OF THE JOIN PLUS 5` means the same: when arithmetic follows the noun, the whole of it is the anchor.
The operator may also start the next line, indented as any continuation is.

**What a noun names depends on where it is written, and on what holds it.**
Usually it is the position in the life of the obligation whose `HENCE` or `LEST` the noun is written in (and `THE ARMING` written in a top-level obligation's own lines is that obligation's own arming).
The exception is a noun inside an obligation that is handed on as a value, in the fourth point below.
That has four consequences worth knowing before you rely on it:

- **A function or a rule defined elsewhere receives the instant as an argument.** A top-level rule cannot read `THE JOIN`, because it is not written under any `HENCE`. Give it a `GIVEN`, and pass the instant from where it is meaningful, as the second line of the example above does (or by name, `WITH start IS THE JOIN`).
- **A `WHERE` name for a noun keeps the instant it was written under.** In the example below, `receipt` is written in the `HENCE` of the tenant's obligation, so it is the tenant's signature, and it stays that instant two obligations further down. A bare `THE JOIN` in the refund's `WITHIN` would instead name the landlord's acknowledgement.

  ```l4
  PARTY Tenant MUST sign WITHIN 30
  HENCE (    PARTY Landlord MUST acknowledge WITHIN 5
             HENCE (PARTY Landlord MUST refund WITHIN 30 OF receipt)
         WHERE receipt MEANS THE JOIN)
  ```

- **In the next obligation's own `PROVIDED` or `WITHIN`, the noun still names the obligation before it.** In `HENCE (PARTY Bob MUST pay n PROVIDED n AT LEAST THE JOIN …)`, `THE JOIN` is the time of the act that completed the _previous_ obligation, not the time of the payment being tested. The `PROVIDED` is written in the previous obligation's `HENCE`, and that is the obligation the noun belongs to.
- **Inside an obligation handed on as a value, a noun is read where that obligation runs.** An obligation defined in a `WHERE`, passed in by a `GIVEN`, or returned by a function is attached under some other obligation's `HENCE` or `LEST` when it runs, and every noun inside it (in its `WITHIN`, its `PROVIDED`, its action) names a position of the obligation it is attached to, exactly as its anchors do (see [Where an anchor is refused](#where-an-anchor-is-refused)). That keeps a deadline where it was when a continuation written inline is factored out into a `WHERE`. A `NUMBER` is different: a `WHERE` name for a noun is fixed where it is written, as the second point says.

  **So moving a noun between an obligation and a `WHERE` name changes what it means, and nothing reports it.**
  Below, the tenant signs at 4 and the landlord acknowledges at 10, and `k` is attached under the acknowledgement's `HENCE`.
  Written as it is, `k`'s `THE JOIN` is the acknowledgement, so the refund is due at 15.
  Write the same deadline as `WITHIN 0 OF t`, with `WHERE t MEANS THE JOIN PLUS 5` on a line of its own under it, no further in than `PARTY`, and `t` is a number fixed where `k` is defined, in the `HENCE` of the tenant's obligation: it is the signature plus 5, and the refund is due at 9.
  On the same line as the `WITHIN`, or further in than `PARTY`, that `WHERE` belongs to the `WITHIN`, which is inside the obligation, and the refund is due at 15.

  ```l4
  PARTY Tenant MUST sign WITHIN 30
  HENCE (    PARTY Landlord MUST acknowledge WITHIN 30
             HENCE k
         WHERE k MEANS PARTY Landlord MUST refund WITHIN 0 OF (THE JOIN PLUS 5))
  ```

  The same holds for a `PROVIDED` inside `k`: `n EQUALS THE JOIN` there tests against the acknowledgement's time, 10, not the signature's, 4.
  (`jl4/examples/ok/every/run-lifecycle-values.l4` §12 runs both pairs.)

On a join line (the `WITHIN` after `ONCE ALL HAVE`), `THE ARMING` as a value is the `EVERY`'s own arming, as `OF THE ARMING` is there, however deeply the `EVERY` is nested.
That holds for the noun written on the join line itself.
A `WHERE` name for `THE ARMING` written in the enclosing `HENCE` is a number fixed there, so it is the arming of the obligation that `HENCE` belongs to, not the `EVERY`'s (§10 of the same file).

**A default for an instant that may not exist.**
An anchor must be an instant, never a `MAYBE`: a `RECALL` of a fact that may never have been recorded is refused there, and the language supplies no default.
If the fact may not have been recorded, write the default yourself, for example the arming:

```l4
WITHIN 5 OF (fromMaybe THE ARMING (RECALL `notice served`))
```

Use this only when the fact is certain to be recorded _before_ the obligation is entered.
The anchor is worked out once, at the first event the obligation looks at.
If the notice is recorded later than that, the deadline still counts from the default, and nothing reports that it did: the result is a breach or a fulfilment computed from the wrong instant.

### Anchored examples

**Example file:** [within-example.l4](within-example.l4) — these rules, each with a trace showing the deadline its anchor produces.

```l4
DECLARE Person IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF pay HAS amount IS A NUMBER
                         deliver
closingDate MEANS 20

-- Simple deadline: 30 units from when the obligation is entered
GIVETH A DEONTIC Person Action
simple MEANS PARTY Buyer MUST pay 100 WITHIN 30

-- The cure period runs from when payment fell due, not from the day the
-- buyer finally paid
GIVETH A DEONTIC Person Action
cure MEANS
  PARTY Buyer MUST pay 100 WITHIN 30
  HENCE (PARTY Seller MUST deliver WITHIN 5 OF THE DEADLINE)
  LEST  BREACH

-- "Within 10 days of this agreement": counts from when the outer obligation
-- was entered, however long the buyer took to pay. (One level down only:
-- an obligation nested a level deeper would count from the seller's
-- arming, the nearest enclosing obligation.)
GIVETH A DEONTIC Person Action
`of this agreement` MEANS
  PARTY Buyer MUST pay 100 WITHIN 30
  HENCE (PARTY Seller MUST deliver WITHIN 10 OF THE ARMING)
  LEST  BREACH

-- An absolute deadline on the trace's own clock: due at 20 + 5 = 25
GIVETH A DEONTIC Person Action
absolute MEANS PARTY Seller MUST deliver WITHIN 5 OF closingDate
```

A unit word is ordinary L4, not syntax: `WITHIN 5 days OF THE DEADLINE` checks once `days` is defined (`GIVEN n IS A NUMBER GIVETH A NUMBER DECIDE n days IS n`). Until it is, the file fails — how depends on what else is in scope. In a file with no imports and no other mixfix definition, like the one above, `5 days` parses as an application and the checker reports _could not find a definition for the identifier `days`_; once any mixfix operator is in scope (after `IMPORT prelude`, say, or one `DECIDE a plus b IS …`), the parser only accepts operator words it knows, and stops at `days` with _unexpected days_. Either way the fix is the one-line definition.

An anchored deadline may already be in the past when the obligation is entered — `WITHIN 5 OF closingDate` on a contract that begins after `closingDate + 5`. Such an obligation could never be met. It is not refused when the file is checked, because the deadline is a value the run works out; instead the run reports it in a note, under `Notes:`, naming the obligation, when it was entered and the deadline it already had. The obligation then fails at the instant it was entered, not before it existed, and its `LEST` counts from there: a `WITHIN 5 OF 0` entered at 20 with `LEST … WITHIN 10` fails at 20 and its reparation is due at 30. A `MAY` entered after its deadline lapses then, and a `SHANT` is kept then. The common way to write one by accident is `WITHIN d OF THE ARMING` inside a `HENCE` or `LEST`, where `THE ARMING` is when the obligation it continues was entered, not this one; the note says so when that is the cause.

The failure is found, as always, when the next event comes. One spelling needs none: an obligation written `PROVIDED FALSE`, which nobody can meet, fails as soon as it is entered if its deadline is over by then, and with no note. The [`lasting`](../libraries/lasting.md) library is built on it.

```l4
GIVETH A DEONTIC Person Act
`nobody can` MEANS PARTY Seller MUST deliver PROVIDED FALSE WITHIN 0 OF 3 LEST BREACH BY Seller

GIVETH A DEONTIC Person Act
`works out to false` MEANS PARTY Seller MUST deliver PROVIDED (1 EQUALS 2) WITHIN 0 OF 3 LEST BREACH BY Seller

#TRACE `nobody can` AT 5 WITH          -- a breach by the Seller at 5
#TRACE `works out to false` AT 5 WITH  -- still open: PARTY Seller MUST deliver PROVIDED (1 EQUALS 2) …
```

Only the word `FALSE` is recognised. A condition that merely works out to false is looked at when somebody acts, so a trace that ends there still shows the duty as open. With a later event, such as `WAITUNTIL 6`, both are a breach at 5.

### Dates as anchors

A `DATE` anchor is lowered to its serial (what `DATE_SERIAL` computes), so `WITHIN 0 OF (YMD 2026 6 30)` means _by 30 June 2026_ on a trace that counts in days.
Start the trace at a date, `AT (YMD 2026 6 1)`, and write each event's time as a date (`IMPORT daydate` for `YMD`): that is a [dated trace](dated-traces.md), which counts in days and prints every instant as a date in text output.
A trace started `AT (DATE_SERIAL (YMD 2026 6 1))`, with its events stamped the same way, counts on the same day numbers and prints them as numbers.
The one-word spelling of the same deadline is `BEFORE (YMD 2026 6 30)`, [below](#before).
A trace that starts at a number does not declare which scale it is on; what the machine does instead is refuse to lower a date onto a clock that no calendar date has a serial for — an obligation entered when the clock read less than `DATE_SERIAL (YMD 1 1 1)`, 365, as at the start of a trace `AT 0` — naming the edge and the date, rather than counting from a serial in the hundreds of thousands silently, as it did before 2026-09-16.
On a number trace, an obligation entered at 365 or later is not caught, even if the trace started `AT 0`.

### Where an anchor is refused

The type checker refuses a lifecycle anchor where the position it names does not exist, and says so:

- `THE JOIN` and `THE DEADLINE` on an obligation that is not inside any `HENCE` or `LEST` — there is no enclosing obligation. `THE ARMING` is allowed there: it is the obligation's own arming, which is the default.
- `THE JOIN` under the `LEST` of a `MUST`, `DO` or `MAY` — the enclosing obligation was not completed, so its join never fired. Under the `LEST` of a `SHANT` it is allowed, and is the act that broke the prohibition.
- `THE DEADLINE` where the enclosing obligation has no `WITHIN` at all.
- An `OF` expression that is neither a `NUMBER` nor a `DATE`.

The same refusals apply to the nouns used as [values](#the-anchor-words-as-values), wherever they are written: `THE JOIN` or `THE DEADLINE` in a top-level rule, in a top-level rule's `WHERE`, or in a function's body; `THE JOIN` under the `LEST` of a `MUST`, `DO` or `MAY`; `THE DEADLINE` under an obligation with no closing edge; and either of them anywhere in a join line's `WITHIN`.
`THE ARMING` as a value is refused wherever no obligation has been entered where it is written.
It can be read in an obligation's own lines (its party, its action and `PROVIDED`, its `AFTER` and `WITHIN`, an `EVERY`'s join line) and anywhere inside a `HENCE` or `LEST`.
Everywhere else it is refused when the file is checked: in a top-level rule's `WHERE t MEANS THE ARMING`, in a top-level rule's body, and in the body of a function or an `@export`ed decision, which is read where the function is defined, not where it is called.
An `EVERY`'s `IN` roll and its `WHO` or `WHOSE` filter are not among its own lines either: they are read before any member's obligation is entered, so `THE ARMING` there is refused unless the `EVERY` sits under a `HENCE` or `LEST`.
To use the instant in a function, pass it as an argument from one of those places: `WITHIN 0 OF (f THE ARMING)`.
(These used to check clean and be refused by the run on every input.)

The checker sees only where an anchor is _written_. A top-level rule referenced by name inside a `HENCE` (`HENCE cure`), and a `WHERE` local, are checked where they are written — outside any `HENCE` or `LEST` — and so cannot use `THE JOIN` or `THE DEADLINE`: write the anchored obligation inline under the `HENCE`. `THE ARMING` is accepted in such an obligation's own lines, and when the rule runs it names the arming of the obligation the continuation is attached to (its own, when there is none), so factoring an inline continuation out into a `WHERE` does not move its deadline, nor does putting the local inside a `RAND` or `ROR`.

Two refusals only a run can make, because the checker cannot see them, are reported when the rule runs, naming the cause:

- `THE DEADLINE` in the `HENCE` of a barrier (`ONCE ALL HAVE`) whose group turned out to be _empty_ and whose `ONCE` line has no `WITHIN` — nobody had a deadline to meet, so there is none to name.
- An obligation written under one `HENCE` and handed on as a value to a place where the position does not exist — `THE JOIN` attached under a `LEST`, `THE DEADLINE` attached under an obligation with no `WITHIN` — whether it is attached on its own or as one operand of a `RAND`/`ROR`.

Under `EVERY` the same anchors work on the act's `WITHIN`, and a join line's own `WITHIN` may be anchored to `THE ARMING` or to an instant; see [EVERY](EVERY.md#anchored-deadlines-under-a-join).

### What the exports do with an anchor

The evaluator is the only consumer that resolves an anchor. The others carry it as written, and say so:

- The state graph (`l4 state-graph`) labels the edge with the closing edge as the source spells it — `[5 OF THE JOIN]`, `ONCE ALL HAVE WITHIN 30 OF THE ARMING` — an applied duration bracketed, `[(period OF 2) OF THE ARMING]`, so the label re-parses as L4.
- The BPMN export (`l4 export bpmn`) draws a **plain** `WITHIN` as a timer boundary event. An **anchored** `WITHIN` gets no timer: the boundary event is a _conditional_ event whose condition is the text verbatim, and the fidelity report carries a blocking `P-DEADLINE` note on it naming the anchor — _the duration counts from THE JOIN, and this exporter does not resolve anchors_. That holds even where a timer would have been exact (`OF THE JOIN` on a `HENCE` task starts when the task does); the export declines to work that out. The task's `<documentation>` restates the rule with the anchor in it. See [DMN and BPMN](../../exports/dmn-bpmn.md#what-doesnt-survive).
- The MLIR/WASM export fails closed on an anchored `WITHIN`, as the [AFTER](AFTER.md#what-the-exports-do-with-it) page says.

### Boundary

The deadline boundary is inclusive: an action arriving _exactly at_ the deadline instant is timely. The failure/expiry path fires only once an event's timestamp is _strictly greater_ than the deadline (i.e. the deadline has _passed_).

### Counting days

Read as days, that boundary is the counting rule most statutes use: **the day you count from is not counted, and the last day is.** `WITHIN 14 OF 10` is due on day 24 — an act on day 24 is in time and one on day 25 is late (measured). That is the rule of the Singapore Interpretation Act s 50(a), of EU Regulation 1182/71 Art 3(1), and of the German Civil Code § 187(1), and it applies to both edges of a window: `AFTER 3` opens on the third day after its anchor, not on the day itself.

Two neighbours of that rule are yours to write, not the language's:

- **"Beginning with" the anchor day** (§ 187(2) BGB, and some contracts) counts the first day too, so fourteen days beginning with day 10 end on day 23: write `WITHIN 13 OF 10`. For a month the same advice goes wrong when the month has no such day (`add months` then uses the month's last day): `add months … MINUS 1` on 31 January 2027 gives 27 February, while a statute that counts a month from its start day (the Commonwealth rule, Cth s 2G, as the commons encoding `au-time-rules.l4` has it: the last day is the day before the corresponding day, or the end of the month if it has none) ends on 28 February, so use the named start-day function instead, such as `the last day of months counted straight to the corresponding day` in `subjects/au/_jurisdiction/library/au-time-rules.l4` in `legalese/commons`: L4 ships none, so copy that file beside your module, as its header says. (Ruled 2 December 2026, Time Units bench card U5.)
- **Months, month-ends, business days and public holidays** are calendar questions, and the calendar belongs to a library rather than to `WITHIN`: compute the day with the date library and anchor on it (`WITHIN 0 OF <that day>`, or `BEFORE <that date>`). Numbers on their own are just days on the trace's clock. On a trace that starts at a date, a period from the `periods` library can also go after `WITHIN` and `AFTER` itself, as `WITHIN 2 months` or `WITHIN 1 month`: see [Calendar periods](periods.md). Business days are not among its words; for business days and holiday lists, the [calendar](../libraries/calendar.md) library does the computing.

(Ruled 21 September 2026, EVERY bench card B6.)

## BEFORE

Names an absolute deadline as the closing edge of the window, in one word: `BEFORE (YMD 2026 6 30)` is _by 30 June 2026_. It is the same deadline as `WITHIN 0 OF (YMD 2026 6 30)` (see [Dates as anchors](#dates-as-anchors)), spelled the way the sentence is. The edges are told apart by type: `WITHIN` takes a duration, `BEFORE` takes a date, and each refuses the other's argument by naming the other word — `BEFORE 30` says to write `WITHIN 30`.

```l4
PARTY ...
MUST action
[AFTER opening]
BEFORE date
```

The deadline instant is inclusive, as `WITHIN`'s is: an act stamped on the date itself is timely. `BEFORE` is accepted on the act only; on a join line (`ONCE ALL HAVE …`, `UPON EACH …`) write `WITHIN 0 OF date`, and the checker says so.

```l4
IMPORT daydate

DECLARE Person IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF pay HAS amount IS A NUMBER

-- By 30 June, and not before 4 June (the window opens three days after arming on 1 June)
GIVETH A DEONTIC Person Action
`by june` MEANS PARTY Buyer MUST pay 100 AFTER 3 BEFORE (YMD 2026 6 30)

#TRACE `by june` AT (DATE_SERIAL (YMD 2026 6 1)) WITH
  PARTY Buyer DOES pay 100 AT (DATE_SERIAL (YMD 2026 6 4))
```

**The limit.** A date lands on the trace's clock only when the trace is stamped in date serials, as above. Nothing yet declares a contract's scale, so an obligation entered when the clock read less than `DATE_SERIAL (YMD 1 1 1)`, 365, has its `BEFORE` refused by name at run time rather than silently compared against a serial in the hundreds of thousands; one entered at 365 or later is not caught, even if the trace started `AT 0`. The [AFTER](AFTER.md#the-absolute-forms-after-date-before-date) page has the same sentence for `AFTER date`.

## HENCE and LEST

`HENCE` names what follows when the rule is complied with, and `LEST` what follows when it is not.
Each can be `FULFILLED`, `BREACH`, or another rule, so rules chain into a contract.
A `LEST` that is another rule expresses a remedy, such as a penalty or a grace period:

```l4
DECLARE Party IS ONE OF Borrower
DECLARE Action IS ONE OF pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`payment with penalty` MEANS
  PARTY Borrower
  MUST pay 1000
  WITHIN 30
  HENCE FULFILLED
  LEST
    PARTY Borrower
    MUST pay 1100
    WITHIN 15
    LEST BREACH
```

Which branch is taken, and what is used when it is left out, depends on the modal:

| Modal              | `HENCE` is taken when                  | `LEST` is taken when                                      | `HENCE` default | `LEST` default |
| ------------------ | -------------------------------------- | --------------------------------------------------------- | --------------- | -------------- |
| `MUST`             | the action is taken in time            | the deadline passes without it                            | `FULFILLED`     | `BREACH`       |
| `MAY`              | the action is taken in time            | the deadline passes without it (permission not exercised) | `FULFILLED`     | `FULFILLED`    |
| `SHANT / MUST NOT` | the deadline passes without the action | the action is taken                                       | `FULFILLED`     | `BREACH`       |
| `DO`               | the action is taken in time            | the deadline passes without it                            | `FULFILLED`     | `BREACH`       |

For a prohibition the polarity flips: the deadline passing quietly is the good outcome. `HENCE` always names the outcome the rule wants, and `LEST` the one it does not.
Not using a permission is not a breach unless you make it one: a `LEST BREACH` after a `MAY` breaches when the permission goes unused.

Writing a default out does not change it.
On one party's `MUST`, `SHANT` or `DO`, a plain `LEST BREACH`, with no `BY` and no `BECAUSE`, means exactly what leaving the `LEST` off means: the breach names the party, the action it owed and the deadline it missed, or, for a `SHANT`, the act that broke it.
A `LEST BREACH` after a `MAY` is not a default (a `MAY`'s default is `FULFILLED`), and its breach names nobody, as does any other `BREACH` with no `BY`: after `HENCE`, as a branch of an `IF` or an operand of `RAND` or `ROR`, with a `BECAUSE` and no `BY`, or as the `LEST` of an [EVERY](EVERY.md#the-join-line-once-or-once-per-member) group that waits for everyone (`ONCE ALL HAVE`).
A `LEST BREACH` on an obligation that is itself an operand of `RAND` or `ROR` is still one party's, and names it, and so is each member's under an `EVERY` that goes `UPON EACH`.

### Which rule a HENCE or LEST belongs to

A rule has no closing word, so a rule written under another rule's `HENCE` or `LEST` is still open when the next `HENCE` or `LEST` comes.
The columns of the two rules' clauses decide which rule it belongs to.
A rule's clauses are its `MUST`, `WITHIN`, `HENCE`, `LEST` and the like, and its clause column is the column of the leftmost of them on a line below its `PARTY`.
A rule written on one line has its `PARTY`'s column as its clause column.
**A `HENCE` or `LEST` on a line of its own, written at the column of the outer rule's clauses and not at the nested rule's own, belongs to the outer rule and ends the rule nested inside it.**

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  deliver
  pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`sale with a late fee` MEANS
  PARTY Seller
  MUST deliver
  WITHIN 3
  HENCE
    PARTY Buyer
    MUST pay 100
    WITHIN 7
    LEST
      PARTY Buyer
      MUST pay 120
      WITHIN 14
  LEST BREACH BY Seller
```

The last `LEST` lines up with the Seller's `MUST`, `WITHIN` and `HENCE`, so it is the Seller's: a Seller who does not deliver within 3 days is in breach.
The `LEST` indented under the Buyer's rule lines up with the Buyer's clauses, so it is the Buyer's: a Buyer who has not paid 100 within 7 days owes 120.

The same holds when the inner rule is written on its `HENCE`'s line:

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  deliver
  pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`sale` MEANS
  PARTY Seller
  MUST deliver
  WITHIN 3
  HENCE PARTY Buyer MUST pay 100 WITHIN 7
  LEST BREACH BY Seller
```

The `LEST` on the last line lines up with the Seller's clauses, so it is the Seller's.
On one line, though, a later `LEST` belongs to the rule on that line: in `HENCE PARTY Buyer MUST pay 100 WITHIN 7 LEST BREACH BY Buyer`, the `LEST` is the Buyer's.

A rule's clauses can sit further right than its `PARTY`, as on the [EVERY](EVERY.md) page, and then a rule nested inside can be written further left than them:

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  deliver
  pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`sale with clauses indented` MEANS
  PARTY Seller
      MUST deliver
      WITHIN 3
      HENCE
    PARTY Buyer
    MUST pay 100
    WITHIN 7
    LEST BREACH BY Buyer
      LEST BREACH BY Seller
```

The first `LEST` lines up with the Buyer's clauses, so it is the Buyer's, although it is left of the Seller's.
The second lines up with the Seller's clauses, so it is the Seller's.

The whole rule, for a `HENCE` or `LEST` on a line of its own after a nested rule, taken in this order:

1. At the column of the nested rule's own clauses, it is the nested rule's.
2. Otherwise, at the column of the outer rule's clauses, it is the outer rule's, and the nested rule ends.
3. Otherwise, if it is right of either rule's clauses, it is the nested rule's, even at a column that lines up with nothing.
4. Otherwise, left of both, it is the outer rule's, unless it is also at or left of the column where the definition starts (column 1 inside brackets): then it ends the definition instead of going to the outer rule, as **What is refused** below says.

With rules nested deeper, this is applied one level at a time, from the innermost rule out.
Rule 1 comes first, so when the nested rule's clauses are at the same column as the outer rule's, a `HENCE` or `LEST` at that column is the nested rule's.
To give it to the outer rule, put the nested rule in brackets.
Brackets end a rule outright, as in `HENCE (PARTY Buyer MUST pay 100 WITHIN 7)`, and a rule inside brackets competes only with the rules inside the same brackets.

**What is refused.** A `HENCE` or `LEST` that belongs to a rule by the steps above, when that rule already has one (a second `LEST`, a second `HENCE`, or a `HENCE` after the `LEST`), is refused with an error that names the rule, rather than given to another rule.
`HENCE` comes before `LEST`.
A second `LEST` on a rule's own first line is refused the same way: it belongs to the rule on that line, as above, even when a rule outside still has its `LEST` free.
A `HENCE` or `LEST` on a line of its own at the column where its definition starts (column 1 inside brackets), or left of both that column and its rule's clauses, with no rule around that definition to take it, belongs to no rule, unless the rule's clause column is that column too, which makes it the rule's.
It is refused with an error that names the outermost rule above it and says where to write it: at that rule's clauses, and, when what follows that rule's `HENCE` ends with a rule not in brackets, with what follows that `HENCE` in brackets too.
When the keyword's body is on the next line, the body has to stay right of the keyword, so if the column the error gives is at or right of the body's column, move the body too.

In a few places these refusals name no rule, and the error is a plain "unexpected" one instead; the file is refused all the same.
For a second `LEST` on a rule's first line, that is when the rule is the right operand of an operator such as `RAND`, `ROR`, `OR`, `AND`, `PLUS` or `EQUALS` (the error is at the operator), the value in `f WITH x IS …` (at the `WITH`), the operand of an operator you defined yourself (at the rule's `PARTY`), or a function's argument written as a bullet (at the bullet).
That holds inside brackets too: with the whole of a `HENCE` in brackets and the rule a `RAND` operand inside them, not in brackets of its own, the error is at the `RAND`.
For a `HENCE` or `LEST` at or left of its definition's column, it is when the rule is the right operand of an operator, the operand of an operator you defined yourself, the value in `f WITH x IS …`, or a function's argument; the error is at the keyword.
When the rule is the value of a `RECORD`, `COMMIT` or `ATTEST`, a definition inside that value included, a `LEST` there gets the same plain error, and a `HENCE` is not refused at all: it is the `RECORD`'s, `COMMIT`'s or `ATTEST`'s own `HENCE`.
For a keyword at or left of its definition's column, a rule inside another rule's `AFTER`, `WITHIN` or `BEFORE` is not one of these places: the rule outside it names the keyword.

**What is not placed this way.** Only the clauses of the rule a nested rule is written under count, not those of rules further out.
In a layout where a rule two levels out has its clauses right of the rule one level out, a `HENCE` or `LEST` that lines up with the rule two levels out can stay with the innermost rule, with no error; brackets settle it.
A rule's `AFTER`, `WITHIN` and `BEFORE` come before its `HENCE`.
One written after a nested rule is read as the nested rule's, whatever its column, and nothing says so.
If the nested rule already has one, it is refused instead.
When rules are combined with `RAND` or `ROR` under a `HENCE` or `LEST`, put each one in brackets, as in [RAND and ROR](#rand-and-ror).

Earlier versions of L4 gave a `HENCE` or `LEST` written after a nested rule to the innermost rule still open that had that slot free, whatever the keyword's column, as long as the word after it sat further right than that rule's `PARTY` ([smucclaw/l4-ide#1068](https://github.com/smucclaw/l4-ide/issues/1068)).
So a `LEST` written at the outer rule's clauses could become the nested rule's, with no error, and a `HENCE` written there after the outer rule's `LEST` became the nested rule's `HENCE`.
A contract written that way now reads as its layout shows.
Some layouts that earlier versions accepted are now refused, by the paragraph above: a second `LEST` or `HENCE`, or a `HENCE` after a `LEST`, written where the column points at a rule that already has one.
Earlier versions gave such a keyword to another rule, with no error.

**Rulings.** Two of the refusals in **What is refused** were put to Meng as cards on the Clause Layout Rulings page, and are recorded here with their conditions as printed, except that square brackets mark where an internal working name or label was replaced or left out.
The ruling on card F1 also keeps the first sentence of **What is refused**, the refusal of a keyword whose rule already has that slot used, which came with legalese/l4-ide#825.

- Card F1, Clause Layout Rulings: option A, accepted by Meng on 2026-11-22 at 13:48Z, with no note; conditions as printed: (1) Accepted limit, stated in the PR body and in the page’s “What is refused”: where the nested rule is an infix operator’s right operand (in the fuzz: `ROR`, `RAND`, `OR`, `PLUS`, `AND`, `EQUALS`), the value in `f WITH x IS …`, or under a user-defined infix operator, the refusal is bare and names no rule: at the operator, at `WITH`, or at `PARTY` respectively (18 of the 78 fuzz changes; K1). With the whole `HENCE` body in brackets and an unbracketed `RAND` inside, the bare error moves from the second `LEST` to the `RAND`. (2) A follow-up issue, owner […], to make the refusal survive the parser’s backtracking so those cases name the rule. Not on this branch. (3) Ruling A also keeps #825’s guard (a keyword whose rule’s slot is used is refused, not passed on), which was “[decided by Claude, pending Meng’s review]”; record it with this ruling in `consequences.md`’s “What is refused”, since no spec under `specs/` owns clause layout (a grep for `ownsAt` and #1068 there finds none). (4) On `main` this reaches users only if it is folded into #828 or ported after it lands: […]; https://claude.ai/artifact/E5mW1wi86puTKtE7FPC218 (collection l4-sidedoor-1119).
- Card F3, Clause Layout Rulings: option A, accepted by Meng on 2026-11-22 at 13:48Z, with no note; conditions as printed: (1) The same commit amends `consequences.md:393`, step 4, so that a keyword at or left of the column where its definition starts ends the definition rather than going to the outer rule, and A’s new sentence keeps the exception the parser has: an earlier clause of that rule at that column makes the keyword the rule’s. The page and the parser then agree. (2) The page sentence A adds, and the PR body, say where the error stays bare, as on `unstable`: measured, when the rule is a `RAND` or `ROR` operand; by the code (A skips the refusal wherever `standAside` is set), also another operator’s operand, a `WITH` value, a function’s argument, and the value of a `RECORD`, `COMMIT` or `ATTEST`. (3) The wording can be tightened in review. Every column the message gives must, when followed, be accepted with the keyword on the rule named, except where the keyword’s body is on the next line and moving the keyword alone breaks its indentation; that exception is stated in the PR body, and “move the body too” goes to the follow-up list. (4) If F3 is ported to `main` (folded into #828: […]), its refusal carries the code #828’s body promises, `parse/unexpected-LEST` or `-HENCE`, or #828’s body is corrected to say `parse/syntax-error`; https://claude.ai/artifact/E5mW1wi86puTKtE7FPC218 (collection l4-sidedoor-1119).

### When the next clock starts

**When the next clock starts.** An obligation written under a `LEST` with a plain `WITHIN d` counts its `d` from the moment the failure happened, not from the later event that brought it to light:

| The obligation that failed                                                          | Its `LEST` counts from                                                    |
| ----------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| `MUST`, `DO` or `MAY` whose deadline passed                                         | that deadline                                                             |
| `SHANT` whose forbidden act was done                                                | the act's own timestamp                                                   |
| `EVERY … ONCE ALL HAVE WITHIN d`, when that `d` has passed and not everyone is done | the group's deadline (`d` after the `EVERY` was entered, unless anchored) |

Where a member's own `WITHIN` and the `ONCE` line's are both written, whichever passes first counts, and it makes no difference whether the member acts later: with `EVERY Tenant t … WITHIN 14 … ONCE ALL HAVE WITHIN 10 … LEST … WITHIN 5`, one tenant who signs on day 12, or never, puts the reparation at 10 + 5 = 15. (Ruled 24 December 2026; before it, a tenant who never signed put it at 14 + 5 = 19.)

So in the penalty clause below, Alice's 60 days to pay the larger sum run from day 30, whether the miss came to light on day 31 or on day 90 — a party who misses a deadline and then goes quiet does not push back the start of its own cure period. The same instant can be named outright as `WITHIN 60 OF THE DEADLINE` (see [WITHIN](#within)); for a missed `MUST`, `DO` or `MAY` the two spellings mean the same thing. They differ for a `SHANT`: there `THE DEADLINE` is the end of the prohibition's window, while the plain `WITHIN` counts from the violation. L4 still only _learns_ of a missed deadline when a later event arrives, and that event is offered to the `LEST` obligation, so a late payment that is the first thing recorded can still discharge the reparation it was written for — if it falls within the reparation's own window, counted from the deadline. When one event is past several windows in a chain of `LEST`s — a first chance, a second, a third — it is offered to each in turn until it reaches the first whose window is still open, and that is the obligation it performs or fails; how many other events the trace carries makes no difference to the verdict, and neither does a layer in the chain whose deadline is no later than the one before it (`WITHIN 0`, or anchored at an instant already past). The one chain that walk cannot finish is a `LEST` that names itself with a window that is never open — `WITHIN 0`, a negative `WITHIN`, or an anchored deadline that never moves — so that every incarnation is already past when it is entered; L4 refuses such a contract by name after a thousand hand-offs in a row rather than walking it forever. A breach, when one is finally reported, is dated at the event that revealed it and carries the deadline that was missed; see [When a breach happened](#when-a-breach-happened) for the two instants every failure carries. (Before 2026-09-16 the `LEST` clock started at the revealing event instead. The tutorial [What Follows](../../tutorials/obligations/what-follows.md) works the rule through a late fee and a guarantor.)

## FULFILLED and BREACH

`FULFILLED` and `BREACH` are the two end states. `FULFILLED` means nothing more is owed; `BREACH` means a party failed and nothing absorbed the failure.

```text
LEST BREACH
LEST BREACH BY party
LEST BREACH BY LIST party, party
LEST BREACH BECAUSE reason
LEST BREACH BY party BECAUSE reason
LEST BREACH BY LIST party, party BECAUSE reason
```

`BY` names the party in breach, or a `LIST` of several, one line of the answer each, and [BECAUSE](BECAUSE.md) gives the reason, a STRING.
With no `BY`, a breach names nobody, except a plain `LEST BREACH` on one party's `MUST`, `SHANT` or `DO`, which names that party as a missing `LEST` does ([HENCE and LEST](#hence-and-lest)).

```l4
LEST BREACH BY LIST Seller, Carrier BECAUSE "goods lost in transit"
```

`FULFILLED` is also the natural result for a case where no duty arises: ``IF NOT `conditions are met` THEN FULFILLED ELSE PARTY …``.

### How `l4 render` reads FULFILLED

`FULFILLED` is a word of the language and not of the contract, so `l4 render` does not print it as the result of a rule.
`FULFILLED` means nothing more is owed, so a sentence that ends in it ends there.
`l4 nlg` leaves it out in some places and prints it in others, listed [below](#where-the-keyword-is-still-printed).

| You write                                                             | `l4 render --format text` reads                                                     |
| --------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| ``PARTY Alpha MUST `keep the file` WITHIN 30 HENCE FULFILLED``        | Alpha must keep the file within 30.                                                 |
| ``PARTY Alpha MAY `keep the file` WITHIN 30 LEST FULFILLED``          | Alpha may keep the file within 30.                                                  |
| ``PARTY Alpha MUST `keep the file` WITHIN 30 LEST FULFILLED``         | Alpha must keep the file within 30. Failing that, nothing further is owed.          |
| ``PARTY Alpha SHANT `send the notice` WITHIN 30 LEST FULFILLED``      | Alpha must not send the notice within 30. If that is done, nothing further is owed. |
| ``IF `the file is sensitive` THEN PARTY Alpha MUST … ELSE FULFILLED`` | A conditional duty is: if the file is sensitive, Alpha must keep the file.          |
| A `BRANCH` whose last arm is `OTHERWISE FULFILLED`                    | the arms down to the last that owes something, with no "Otherwise" arm              |
| A `CONSIDER` whose last case is `OTHERWISE FULFILLED`                 | the cases down to the last that owes something, with no "Otherwise" case            |
| ``IF `the file is sensitive` THEN FULFILLED ELSE FULFILLED``          | … means nothing further is owed.                                                    |

A `HENCE FULFILLED` is the default after every modal, and a `LEST FULFILLED` is the default after `MAY` only (the table under [HENCE and LEST](#hence-and-lest)), so the text says nothing of them.
**After `MUST`, `SHANT` and `DO` the default of a `LEST` is `BREACH`, so a `LEST FULFILLED` there says that missing the deadline is harmless, and the text keeps it**: "Failing that, nothing further is owed." after `MUST` and `DO`, and "If that is done, nothing further is owed." after `SHANT`.
Otherwise two rules, one with `LEST FULFILLED` and one with none, would read alike although a breach follows one and not the other.
`l4 nlg` does the same: it leaves out such a `lest` after `MAY`, and after `MUST`, `SHANT` and `DO` it prints "lest nothing further is owed".
Reading a `LEST FULFILLED` after `MUST`, `SHANT` and `DO` as "nothing further is owed", and not as nothing, is assumed, not ruled (decided by Claude 2026-12-16, pending Meng's review).

**A rule that owes nothing whichever way it goes is not read out.**
When every result of an `IF`, a `BRANCH` or a `CONSIDER` is `FULFILLED`, at any depth, the rule reads "means nothing further is owed".
Naming a condition or some of the cases would suggest that something is owed otherwise.
A `RAND` or a `ROR` of `FULFILLED` results is a result that owes nothing for this test, though written on its own it still lists its members.
A `CONSIDER` reads this way only when it has an `OTHERWISE`.
One with no `OTHERWISE` has its cases listed, because a value that matches none of them has no answer: the run stops with an error.
This is assumed, not ruled (decided by Claude 2026-12-16, pending Meng's review).
The same test applies to a last `ELSE` or `OTHERWISE`, so one that owes nothing at any depth is left out like a bare `FULFILLED`.
The arms just before it that owe nothing are left out with it, because a ladder is decided in order and whatever reaches them owes nothing either way.
So a `BRANCH` that gives a duty, then `FULFILLED`, then `OTHERWISE FULFILLED` reads like the `IF` with that one duty, and a `CONSIDER` of the same shape lists the duty's case alone.
An arm that owes nothing stays where a later arm owes something.
The last arm is said after all, and nothing is left out with it, where the arm that would then be last still gives only `FULFILLED`, which happens around a `CONSIDER` with no `OTHERWISE`: without it the rule would end on a condition over results that owe nothing.
This is assumed, not ruled (decided by Claude 2026-12-17, pending Meng's review).

When an `ELSE`, or the `OTHERWISE` of a `BRANCH`, that owes nothing leaves one branch, the branch reads as a sentence and not as a list of one.
A `CONSIDER` that is left with one case stays a list of one.
A result of `FULFILLED` that stays reads "nothing further is owed", because the sentence needs a result: a `THEN FULFILLED` or a `WHEN` case that a later arm which owes something follows, or where the last arm is said, and a member of a `RAND` or a `ROR`.

```text
1. A duty that is waived first is:
    (a) If the file is sensitive: nothing further is owed;
    (b) Otherwise: Alpha must keep the file.
```

The words "nothing further is owed" are assumed, not ruled (decided by Claude 2026-12-16, pending Meng's review), and `--lang he` has a draft Hebrew for them that no Hebrew-speaking lawyer has reviewed.

In `l4 render --format json` the structure is unchanged: the arms the text leaves out are all there, and a `FULFILLED` arm is still a leaf that says `FULFILLED`.
The connector of a `CONSIDER` that owes nothing is "means", as in the text, where it would otherwise be "is determined by".
One kind of leaf does change: a contract written inside another expression, as an argument to a rule or after `GIVEN … YIELD`, is written out as one sentence, and that sentence is the leaf.
Since the text is that leaf, the leaf leaves out what `l4 nlg` leaves out, and says "nothing further is owed" where `FULFILLED` would otherwise remain as a result in the sentence.
This is assumed, not ruled (decided by Claude 2026-12-16, pending Meng's review).

#### Where the keyword is still printed

`l4 render` still prints `FULFILLED` where it is a value set out on its own: a positional argument of a rule, as in "plain of FULFILLED", or a field of a record that is laid out as a list.
Where the value is part of a longer sentence, such as a named argument, a `LIST`, or a record inside a contract written after `GIVEN … YIELD`, it reads "nothing further is owed", like a result.

`l4 nlg` leaves out an `else`, an `otherwise`, a `hence` and a `lest` after `MAY` that owe nothing, and with such an `else` or `otherwise` the arms and cases just before it that owe nothing.
It still prints `FULFILLED`:

- after `then` in an arm that stays, including a `CONSIDER` case and a `BRANCH` arm;
- as a member of a `RAND` or a `ROR`;
- as the whole of an `#EVAL`, including an `IF`, a `BRANCH` or a `CONSIDER` with an `OTHERWISE` that owes nothing, which reads as `FULFILLED` alone;
- as a value: an argument to a rule, an item of a list or a field of a record.

## PROVIDED

`PROVIDED` adds a condition to the action. An event first has to match the action; then the condition is evaluated, with the names the action bound. If it is FALSE, the event does not count and the next one is tried.

```l4
DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF `pay invoice` HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`minimum payment` MEANS
  PARTY Buyer
  MUST `pay invoice` amount PROVIDED amount >= 100
  WITHIN 30

#TRACE `minimum payment` AT 0 WITH
  PARTY Buyer DOES `pay invoice` 50 AT 5
  PARTY Buyer DOES `pay invoice` 150 AT 6
```

The payment of 50 does not count; the payment of 150 fulfils the rule. Without `PROVIDED`, the condition is TRUE.

### THE TIME OF THE ACTION

Inside a `PROVIDED`, `THE TIME OF THE ACTION` is the time of the action being checked, a `NUMBER` on the same clock as the times in a `#TRACE`.
It lets a condition depend on _when_ the party acted, not only on what they did.
It is not the time the duty began, and not the time a deadline passed; the table below sets it beside the other three times of a duty.

```l4
DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF `pay invoice` HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`discounted payment` MEANS
  PARTY Buyer
  MUST `pay invoice` amount
  PROVIDED IF THE TIME OF THE ACTION <= 10 THEN amount >= 80 ELSE amount >= 100
  WITHIN 30

#TRACE `discounted payment` AT 0 WITH
  PARTY Buyer DOES `pay invoice` 80 AT 12
  PARTY Buyer DOES `pay invoice` 100 AT 13
```

The discounted 80 counts only if it arrives by day 10.
At day 12 it does not, so the payment of 80 is skipped, and the payment of 100 at day 13 fulfils the rule.

#### Four times in one duty

The duty above, `discounted payment`, begins on day 0: pay 80 by day 10, or 100 after it, within 30.
A payment of 80 on day 12 does not count, and a payment of 100 on day 13 does.
L4 can name four times in it:

| Name                     | What it is                                                                | In this run |
| ------------------------ | ------------------------------------------------------------------------- | ----------- |
| `THE ARMING`             | when the duty began                                                       | 0           |
| `THE TIME OF THE ACTION` | when the act being checked happened                                       | 12, then 13 |
| `THE DEADLINE`           | when time runs out                                                        | 30          |
| `THE JOIN`               | when the duty was met, the time that what `HENCE` starts next counts from | 13          |

`THE TIME OF THE ACTION` works only inside a `PROVIDED`: it is the time of an action that is being checked, and there is no such action anywhere else.
If nobody acts, there is no action to check, so it is never used; for this `MUST`, the deadline passes, and the duty goes to its `LEST`, or to `BREACH` if it has none.
`THE JOIN` and `THE DEADLINE` can be read only in what follows the duty: `THE DEADLINE` under its `HENCE` or `LEST`, and `THE JOIN` under its `HENCE` (and, for a prohibition that was broken, under its `LEST`).
The example file reads them in a clerk's note under the payment's `HENCE`.
For a `MUST`, `DO` or `MAY` the join is the act that completed it, and a prohibition has its own join, as [Anchoring a deadline with OF](#anchoring-a-deadline-with-of) says.
`THE ARMING` can be read in the duty's own lines as well.
All three are explained under [The anchor words as values](#the-anchor-words-as-values).
They are times of the duty, not of one action.

**Why "action".**
`THE TIME OF THE ACTION` is the time of what the party does.
It is not the start of the duty, and it is not the passing of a deadline.
For an action that takes time, such as work that goes on from one day to another, it is the time that the report of it bears.
Such an action can go into the trace as separate acts, one for each time that matters, such as its start and its stop, or as one report that carries its own stretch of time.
Each act has its own `THE TIME OF THE ACTION`, and [stretches](../libraries/stretches.md) compares a stretch of time with another.

The example file asks L4 for each number.
A guard that holds only when `THE TIME OF THE ACTION` is 12, or 13, is met by a payment on that day and passes over one on another day.
A clerk's note after the duty is accepted only if it gives 0, 30 and 13 for the arming, the deadline and the join, and stays owing otherwise.
**Example file:** [the-time-of-the-action-example.l4](the-time-of-the-action-example.l4)

#### What to know about `THE TIME OF THE ACTION`

Until 2026-12-26 this was written `THE INSTANT`, in two words.
The old words are still read, and mean the same, for one more prerelease: the checker warns, names the new words, and the file runs as before.
Documentation elsewhere still says "an instant" for any point in time; `THE TIME OF THE ACTION` is the time of one action.

- **It is the action's time, not the obligation's.** The obligation above was entered at 0, and the action was taken at 12; `THE TIME OF THE ACTION` is 12. For the time the obligation was entered, use `THE ARMING` (see [The anchor words as values](#the-anchor-words-as-values) above).
- **It is only available inside a `PROVIDED`.** Written anywhere else, at the top level, in a `WHERE` of the rule (a `WHERE` inside the condition itself is part of it, and is fine), in a `HENCE` or `LEST`, as an anchor after `OF`, or in the body of a function, it is a check error that says so, because there is no action there for it to be the time of. To use it in a function, pass it in: `PROVIDED late THE TIME OF THE ACTION`, where `late` takes a number.
- **It is not `NOW`.** `NOW` is the computer's own clock at the moment the program runs, and so are `TODAY` and `CURRENTTIME`; a `PROVIDED` that reads any of them gets a warning. `THE TIME OF THE ACTION` is a time in the contract's own timeline, so the same trace gives the same answer however and whenever it is run.
- **It is the time a read of the norm log is asked at.** Inside a `PROVIDED`, `OUTSTANDING (...)`, `EVER FAILED (...)` and the other phrases of [Reading what became of a norm](norm-log-read.md) are asked as at the time of the action the guard is checking.
- **On a contract that starts on a date, it is a day number.** See below.

#### On a contract that starts on a date

On a [dated trace](dated-traces.md) the clock counts days, as `DATE_SERIAL` counts them: 1 January 2026 is day 739981, not day 0.
`THE TIME OF THE ACTION` is that day number, a `NUMBER`, even though the events are written as dates.
So the rule above, run on a contract that starts on 1 January 2026, compares a number of about 740 000 with 10.
The comparison never holds, and the payment of 80 on 7 January does not count.
The run reports no breach and no error; the obligation is left owing.
The checker warns about it (`lint/dated-time-of-the-action`) when a `#TRACE` that starts on a date runs a rule whose guard compares `THE TIME OF THE ACTION` with a number below 365, as `THE TIME OF THE ACTION <= 10` does, because every date from 1 January 0001 on has a day number of 365 or more.
It sees a comparison written in the guard itself, in the rules the trace's contract names, with the noun and the number written out.
It does not see the same trap by another route: a number that reaches the guard through a function's argument (as `PROVIDED late THE TIME OF THE ACTION` does), a name for the number or the noun (`limit MEANS 10`, or a `WHERE` that names the noun), a sum such as `5 + 5`, or a rule of an imported file.
It checks `THE TIME OF THE ACTION` only; `THE JOIN`, `THE DEADLINE` and `THE ARMING` are day numbers on a dated trace too, and a comparison of one of them with a small number is not warned about.
A rule that the contract names only where it can never be reached, such as in a branch that is never taken, counts as run.
It does not warn about a trace that starts at a number, where `10` means day 10, or about a comparison with a date or with a difference such as `THE TIME OF THE ACTION MINUS start <= 10`.

```l4
IMPORT daydate

DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF `pay invoice` HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`discounted payment by date` MEANS
  PARTY Buyer
  MUST `pay invoice` amount
  PROVIDED IF THE TIME OF THE ACTION <= DATE_SERIAL (YMD 2026 1 10) THEN amount >= 80 ELSE amount >= 100
  WITHIN 30

#TRACE `discounted payment by date` AT (YMD 2026 1 1) WITH
  PARTY Buyer DOES `pay invoice` 80 AT (YMD 2026 1 7)
```

Write the day as a date and turn it into a day number with `DATE_SERIAL`, as the second rule of the example file does, and the payment on 7 January counts: the result is `FULFILLED`.
The first rule of the example file, run at `AT (YMD 2026 1 1)`, shows the trap, and the checker's warning with it.

## Action patterns: reference or wildcard

The action after the modal is a pattern, as in a [CONSIDER](../control-flow/CONSIDER.md): a value, such as `pay 1000` or `deliver "goods"`, matches only that value, and a name is read as follows.

A name written in an action slot means one of two things, and the checker
decides which by looking the name up:

1. **The name refers to something already in scope** -- a `GIVEN` input, a
   `WHERE` local, a name an outer action already bound, a same-module rule, an
   import. Then the action requires _that_ value: the event must equal it,
   the way `WHEN` does in `CONSIDER`.
2. **The name refers to nothing at all.** Then it is a fresh placeholder that
   matches any value in that position, usable afterwards in `PROVIDED` and in
   the `HENCE` that follows the act (see below for where that is). (A name that refers only to the action's own field
   selector -- `amount` naming the `amount` field being matched -- is treated
   the same way, because a selector is a function and can never be the value
   the slot wants. If a function in scope has the same spelling, the name is
   refused: see below.)

There is no keyword to choose between them: whichever is true of the name is
what it means.

A placeholder has a value only where somebody did the act. So it is read in the
`HENCE` of a `MUST`, a `MAY` or a `DO`, and in the `HENCE` of an `UPON EACH`,
where every member has its own. It is not in scope in the `HENCE` of a `SHANT`,
which runs when nobody did the act, nor in the `HENCE` of an `ONCE ALL HAVE`,
which runs once for the whole group, each of whose members bound a name of its
own; nor is it in scope in a `LEST`. In those places the name means what it
means anywhere else nothing of that spelling is in scope. An action that writes
it again binds a new placeholder, as in the second case above, and `l4 check`
reports it where it is read as a value, with the reason
(`check/unknown-identifier`; see [I could not find a definition for the
identifier](../errors/README.md#i-could-not-find-a-definition-for-the-identifier)).
Where the name is also the name of a field of the action, as in `pay amount`
for a field called `amount`, a value read of it finds the field's selector, a
function, and the error is a type mismatch that says so; give the placeholder
a name of its own to get the message above.

```l4
-- kept: nobody paid by day 5, so there is no amount; the second `amount` in the
-- action of the HENCE is a new name, and any payment fulfils it
PARTY buyer SHANT pay amount WITHIN 5 HENCE (PARTY buyer MUST pay amount WITHIN 9)
```

```l4
-- pay is a pattern; amount matches any figure and is bound for later use
PARTY buyer MUST pay amount PROVIDED amount >= 20

-- price is a GIVEN input, so it must be paid exactly, not matched loosely
GIVEN price IS A NUMBER
GIVETH A DEONTIC Actor Action
`fixed payment` MEANS PARTY buyer MUST pay price WITHIN 30
```

**Whole actions and other expressions** are read the same way they always
were: evaluated, and compared against the event for equality. A compound
expression should be parenthesized so it does not swallow what follows it:

```l4
PARTY lender MUST (send capital to borrower)
PARTY Alice  MUST transfer (price PLUS 50) recip WITHIN 30
```

Brackets that hold a call of a rule are read as the call, as they are anywhere in
an expression: ``MUST pay (price `plus` 50)`` calls the rule `_ plus _`, and
``MUST pay (n `doubled`)`` calls `_ doubled`. A name applied with `OF`, as in
`(double OF price)`, is the application it says. If the brackets start with a
constructor and call a rule, as in ``(Red `mixed with blue`)``, they are read as
a pattern, and `l4 check` refuses them: give the value a name in a `WHERE` and
write that name in the action.

`recip` above still follows the rule at the top of this section: a reference
if something in scope is called `recip`, a placeholder otherwise.
A name written with a heading before it, as in `` `Sale`.deliver ``, is never a placeholder.
If nothing answers to it, because the heading or the name is misspelled, not all the headings above the definition are written, or the name is only a field of the action, the file is refused ([`check/unknown-identifier`](../errors/README.md#check-unknown-identifier)).

A function cannot be compared, so naming one as an input of the action is an
error: an event matches only a value equal to the one in the action, and two
functions are never equal. `l4 check` says so
(`check/action-pattern-not-comparable`; see
[A function named in an action](../errors/README.md#a-function-named-in-an-action)).
To compare with what a function gives, apply it in brackets, as in
`MUST pay (double 5)`.

A field of the action that is also the spelling of a function in scope is
refused in the same way. The function can be one the file defines or an
imported one, such as the prelude's `sum`, `count` or `max`. The field is a
placeholder where it is written, so the function is the name's only other
meaning, and `l4 check` reports `check/action-pattern-not-comparable` and
nothing else. When several functions have the name, as the prelude's two `max`
do, the error lists each one with its type. Give the placeholder a name that
nothing else in scope uses: ``MUST `pay invoice` `invoice sum` ``. A use of the
name in the rule's `PROVIDED` is the placeholder where it is compared, as in
`sum > 0`, and the function where it is applied, as in `sum (LIST 1, 2) > 0`,
and neither draws an error of its own. A use that fits both, such as an
argument of a function that takes a value of any type, draws
`check/ambiguous-identifier`. The exception is a field whose type is a type
parameter of the action's type that no earlier argument of the action has
settled, and the rule's `GIVETH` does not settle it: there the name still means
the function as well as the placeholder, and a comparison draws an error of its
own. Write the new spelling wherever the rule means the placeholder, and those
errors go with the refusal.
A field whose name is also a value in scope, a constant of the file or an input
of the rule, refers to that value like any other name.

The same holds for a value that holds a function, such as a list of functions,
and for a name that is defined further down the file than the rule, when the
input it fills holds a function: no event could match either. The error says
which. A non-empty list of functions cannot be pinned, since comparing two lists
compares their elements and a function cannot be compared. A few values that
would compare are refused as well, `EXACTLY NOTHING` where the input holds a
`MAYBE` of a function, for one. Write the constructor out without the keyword,
`NOTHING`, and it matches the event that carries it.

When a name written as an input of the action refers to a value defined at the
top of the file, or imported, `l4 check` adds a note that says which one, and
where it is defined. An input of a section `GIVEN` draws it as well, as a value at
the top of the file does. There is no note for a name that is the action itself,
for a rule input or other local value, or for an expression in brackets, such as
`(price PLUS 50)`. The note asks for nothing. It is there so that a rule keeps
meaning what it says if a file later defines a name that a placeholder was
already using. If a placeholder was meant, choose a name that is not already
taken. The note is not written beside an error about the name itself, an
ambiguous name or a function that cannot be compared, since it would say the
opposite.

### EXACTLY (deprecated)

`EXACTLY` before a name or an expression says to compare an event's value with
it. `l4 check` warns that the keyword is deprecated (`lint/deprecated-exactly`)
and says what to write instead: the name without the keyword, or the expression
with its parentheses kept. The rule means the same with the keyword as without
it, except in the two cases at the end of this section.

```l4
MUST EXACTLY (send capital to borrower)   -- deprecated
MUST (send capital to borrower)           -- means the same thing
```

The advice to drop the keyword says that nothing is broken, so it is given only
when the whole action checks: beside an error in the action, wherever in it, only
the error is given. An error in the action's `PROVIDED`, `WITHIN`, `HENCE` or
`LEST` does not withhold it.

The warning does not suggest dropping the keyword where that would change the
rule or break it. That is the case when the name refers to nothing in scope, so
that without the keyword it would be a placeholder, and the case when the name
is both a value and a constructor, so that without the keyword it would be the
constructor. Fix the name there. These warnings are given whatever the check of
the name says.

It is also the case for some brackets. Without the keyword, brackets that start
with a constructor or with a name that refers to nothing, or that hold such a
name as an input of a constructor, are read as a pattern, and the rule is
refused or means something else. A field is the same, as in
`EXACTLY (total order)`: the warning says to write it with `'s`,
`(order's total)`, which is read as an expression without the keyword. For any
other such bracket, keep the keyword, or give the value a name in a `WHERE` and
write that name in the action. The same holds for brackets that start with a name
that refers to something and have an input written with `FOLLOWED BY`: without
the keyword they are read as a pattern, which has no reading as a call. These
warnings, too, are given whatever the check of the operand says.

## RAND and ROR

`RAND` and `ROR` combine two rules that run at the same time, on the same events.

- `A RAND B` is fulfilled when both are fulfilled, and breached as soon as either is breached. When both sides fail, the compound is breached at the **earlier** of the two failures, because the first failure already loses it, and the breach names both sides' failures, left first. This holds while the other side is still open, and nothing that the other side does later mends it. A last day over the `RAND` (`EXPIRES`) drops a side that is due after it, and leaves the breach ([Ending on a day](UNTIL.md#ending-on-a-day)).
- `A ROR B` is fulfilled as soon as either is fulfilled, and breached only when both are breached. When all alternatives fail, the compound is breached at the **later** of the failures, when the last alternative missed its chance, and the breach names only the sides whose failure took effect then, each with all of its own failures. A side that failed earlier was a choice nobody took, not a duty, and is not named, whatever event showed it; two sides whose failures took effect at the same instant are both named, left first.

A choice is settled when it happens, not when an event shows it.
An event that comes after a deadline shows that the deadline has passed; it lapsed when it passed, so a side that is fulfilled by it settled the choice then, and the event itself finds the other side already dropped.
Where the event is an act that fulfils a side, both sides take it before L4 decides.
The dropped side does nothing more, whatever it would have done later, and an error it would have met later is never reached.
A side that is lost while the other is still open is dropped too, and is no longer printed in what remains to be done.
A side can be lost before L4 can tell, when its failure waits inside a `RAND` beside a part that is still open.
Once an event later than its failure has passed, such a `RAND` counts as lost, and is dropped with its open part, if the other side is still open after that event; if the other side's failure then turns out to have taken effect no earlier, the breach is dated at the later of the two and names the side or sides whose failure took effect then.
If the other side is lost too, the `RAND` keeps running its open part, and a later failure there joins its list, as it would in a `RAND` on its own.
So an `ROR` whose sides are both lost runs on to the end of the trace while either still has an open part, and a part that starts itself again in a `LEST` adds its failures to the list at every level, up to the limit on how many failures one breach may gather ([More failures were joined into one breach than the limit](../errors/README.md#eval-too-many-joined-failures)).
So which failures the breach names depends on when the failures took effect, not on which events showed them: a tick that nobody acts on does not change it.
Two sides that are the same obligation are not merged, so a rule that starts itself again on both sides of an `ROR` doubles what it waits on each time.
Where the rule starts itself again under a `HENCE` as well as a `LEST`, the limit on obligations open at once stops it (see [Rules that start themselves again](rules-that-start-themselves-again.md)); with an `ROR` under the `LEST` alone and one event very many windows past, the limit on steps stops it, as it does a `RAND` (see [WITHIN](#within)).

A `MAY` with a `WITHIN` or a `BEFORE` that nobody uses is fulfilled when its time is over, so as a side of an `ROR` beside a duty it fulfils the `ROR`, and the duty goes with it: `(PARTY Landlord MAY terminate WITHIN 20) ROR (PARTY Landlord MUST repair WITHIN 60)` is `FULFILLED` when nobody acts, though the repair was due on day 60.
The same holds whatever the permission would have led to in its `HENCE`, and when it is used by its name: L4 reads what is written.
A permission with a `LEST` of its own does what the `LEST` says instead.
[When the Text Says Or](../../tutorials/obligations/when-the-text-says-or.md) goes through the clauses that say "or", with what to write for each.
`l4 check` says so ([A contract that is left by an ROR](../errors/README.md#lint-exit-by-ror)), and prints ways to write it instead, according to whether the duty begins only when the permission has lapsed or runs from the start.
Where the duty is not one plain `WITHIN`, or the permission lasts as long as the duty, or longer, it prints only the second; in the second case the duty as the `LEST` of the permission would begin after its own last day.
Where the permission has something in its `HENCE`, it says that the `ROR` is lost in the same way and prints only the second; where the permission is used by its name, or an `EXPIRES` stands over such an `ROR`, it says nothing.

A side of an `ROR` that refuses does not end the run when it is reached (card S1 of the Semantics Rulings bench, NORM-LOG-SPEC §6.1).
The side that refused takes no more events, and the others go on.
A side that is fulfilled outweighs the refusal, at any event and whichever side is written first: ``(REFUSE "not modelled") ROR `pay` `` is fulfilled when `pay` is, and so is `` `pay` ROR (REFUSE "not modelled") ``, where the first used to refuse and the second was fulfilled.
The refusal is the answer when no side is fulfilled and none is waiting, and the first refusal written is the one reported when two sides refuse.
An error or a loop in any side is reported at once, at the event where it happens, in every side whichever is written first, so how a chain is bracketed does not change the answer: with `a` fulfilled by an act at 1, `b` dividing by zero when it starts and `c` refusing, `(a ROR b) ROR c`, `a ROR (b ROR c)`, `a ROR (c ROR b)` and `c ROR (a ROR b)` all report the division.
When the events end with a refusal held and another side still owed, the answer is what is left of the `ROR`, with the refusal kept as one of its sides: `REFUSE "not modelled" ROR PARTY P MUST x WITHIN 4 HENCE FULFILLED`, in the text and in `--json` (condition (3) of the card).
A call that goes on from it starts that side again, which refuses at once and is held again, so a run cut in two answers as one run does, and `l4 explore` and the what-if go on from it.
A move after which nothing is left but the refusal, such as a deadline passing on the side that was owed, is untried, with the refusal as the reason, which makes the exit status of `l4 explore` 2 where nothing is violated.

An `ROR` with a side that reads an input that is not known still runs as every `ROR` ran before N17 was built: its left side over the whole trace, then its right side only if the left was not fulfilled, with a lost side kept in what remains; its breach names the same sides as one run in step.
The order an undetermined side takes in step (UNKNOWN-EVALUATION-SPEC U14, proposed, not landed) is not built.
This rule for an `ROR` is NORM-LOG-SPEC's N17 (ruled 2026-10-26); merging two sides that are the same obligation is not built.
Which failures a lost `ROR` names is card S4 of the Semantics Rulings bench (option C, CSL's answer, 2026-12-16), recorded in NORM-LOG-SPEC §6.1; before it, the breach named every side's failures, left first, as a `RAND`'s does.

In both, the order the operands are written in makes no difference to when, or to which failure decided it; see [When a breach happened](#when-a-breach-happened).

```l4
DECLARE Party IS ONE OF Seller
DECLARE Action IS ONE OF ship, `arrange pickup`

GIVETH A DEONTIC Party Action
`either way of delivering` MEANS
     (PARTY Seller MUST ship WITHIN 14 HENCE FULFILLED LEST BREACH)
  ROR
     (PARTY Seller MUST `arrange pickup` WITHIN 7 HENCE FULFILLED LEST BREACH)
```

`RAND` binds more tightly than `ROR`: `A ROR B RAND C` means `A ROR (B RAND C)`.
A combination can follow `HENCE` or `LEST`, so one event can start several duties.

What remains to be done prints with the word the rule used between its parts, `RAND` or `ROR`.
A part that is itself a `RAND` or an `ROR` is put in brackets, except a run of the same word, which stays bare: `A RAND B RAND C`.
The line shows how the parts are grouped, but it is not L4 to paste back, because an obligation's `HENCE` or `LEST` would take what follows it.

### Whose record a party's is

`RECORD` writes in the record of the party whose act, or whose missed deadline, led to it, and `` RECALL Ann's `signed` `` reads Ann's.
A party can be a record or a list, and then it is the same party wherever it is written: two that `EQUALS` calls equal have one record, as an act by one of them discharges a duty of the other.

- **If a part that nobody supplied decides whose record is read**, such as the age in `` Person "Ann" `an age` ``, the `RECALL` waits on that value, and `l4 run` says which it needs.
- **A party that is itself a value nobody supplied**, such as a section's `GIVEN tenant IS A Person` that no test fills, goes by its name: two names are two parties, whatever they turn out to be.
  Inside a party such a name is a part like any other: `Human tenant` and `Human landlord` may turn out to be one, so a `RECALL` of either's record waits.
- **If a part of the party cannot be worked out**, because it stops with an error or is a function, the `RECALL` or `RECORD` stops too.
- **A `COMMIT` needs no such answer**, since the official record is one for all, so it does not work the party out.
  In the listing, `party=` then shows `…` for a part that nothing has needed.

### What a record holds

A record holds its value as it was when it was made, with everything in the value, such as the elements of a `LIST`.
So a clerk who checks on day 2 and records ``(LIST (RECALL OFFICIAL's `shipped`))`` has recorded what was known on day 2, whatever is shipped on day 3.
A part of the value that ends in an error, or waits for a value nobody supplied, matters only to who reads it.

### A record in a name that stands for a step

A step of a contract that has a name records every time it is reached, as the same step written in place does (Meng ruled this on 2026-12-25: "Record every time").
Factoring a step out into a name changes nothing about how many records the ledger holds:

```l4
DECLARE Person IS ONE OF Sam
DECLARE Action IS ONE OF sign

GIVETH A DEONTIC Person Action
`the account` MEANS
  PARTY Sam MAY sign
  HENCE `the signing`

GIVETH A DEONTIC Person Action
`the signing` MEANS
  COMMIT `signed` IS 1
  `the account`

#TRACE `the account` AT 0 WITH
  PARTY Sam DOES sign AT 3
  PARTY Sam DOES sign AT 5
  PARTY Sam DOES sign AT 7
```

Sam signs three times, and the official record holds three `signed` records, as it does with `HENCE COMMIT ``signed`` IS 1 ``the account``` written in place.
Until 2026-12-26 a name that takes no input, such as `` `the signing` `` here, was worked out once and shared, and the official record held one.
A name in a `WHERE` that takes no input is a step in the same way, and so is a name that takes an input, which is worked out at every call.

Where the line is: this is for a name whose value is a duty, one that `HENCE` or `LEST` can name.
A name that gives a number, a text or any other value, and records as it is worked out, is worked out once and its record is made once however often it is used, as it was: `` `stamped` MEANS (RECORD `x` IS 100) PLUS 1 `` is one record however many times `` `stamped` `` is read.

A duty that makes a record is worked out where it is used, wherever it came from, as the same duty written there would be.
So a duty passed in as an input and used twice, or put in a field or a list and taken out twice, records twice, as it does written out twice.
A record that holds a duty is the exception that keeps its meaning: it holds the duty as it was when the record was made, and reading it back records nothing.

Working a duty out again at each use costs what the copies cost.
A name with a record at the bottom of a chain of names that each use the one below twice (`s1 MEANS s2 RAND s2`, and so on) now makes a record for each path to the bottom, and twelve levels make 2048, as the same rule written out would.

### What a side of an ROR recorded

A side of an `ROR` can record as it goes, with `RECORD`, `COMMIT` or an `ADVISE`.
While the choice is open, a `RECALL` sees what every side has recorded so far.
Once a side is fulfilled the choice is made, and from then on a `RECALL` does not see what a dropped side recorded.
The entries stay in the ledger.
`RECALL ALL` still returns them, and `l4 run`'s listing prints each with `(its ROR side was dropped, so RECALL skips it)`.
`l4 explore` asks its properties of the same view a `RECALL` has.

```l4
DECLARE Party IS ONE OF Buyer, Courier, Clerk
DECLARE Action IS ONE OF `pay online`, `pay at the counter`, `check the books`

GIVETH A DEONTIC Party Action
`online` MEANS
    COMMIT `channel` IS "online" HENCE
    PARTY Buyer MUST `pay online` WITHIN 14

GIVETH A DEONTIC Party Action
`counter` MEANS
    PARTY Buyer MUST `pay at the counter` WITHIN 14

GIVETH A DEONTIC Party Action
`the books` MEANS
    PARTY Clerk MUST `check the books` WITHIN 30
    HENCE COMMIT `channel seen` IS (RECALL OFFICIAL's `channel`) HENCE FULFILLED

GIVETH A DEONTIC Party Action
`the sale` MEANS
    (`online` ROR `counter`) RAND `the books`

#TRACE `the sale` AT 0 WITH
    PARTY Buyer DOES `pay at the counter` AT 3
    PARTY Clerk DOES `check the books` AT 5
```

The buyer paid at the counter, so the online side was dropped, and the clerk's `RECALL` answers `NOTHING`.
Had the clerk checked at day 2, before anything settled, it would have answered `JUST OF "online"`.
That holds wherever in the recorded value the `RECALL` stands (see [What a record holds](#what-a-record-holds)).

Four cases are easy to miss.

- **A side that has failed while another is still waiting** keeps its records visible, because nothing has won yet.
  They are skipped from the moment another side is fulfilled.
  When every side fails, the records stay.
- **A name used both inside and outside the `ROR`** records once, the first time it is reached.
  The record is skipped only while every side that used the name has been dropped, so a later use from outside brings it back: a `RECALL` can find nothing and later find the record with no new write.
- **At the instant that settles the choice**, L4 cannot tell whether a `RECALL` on the other side of a `RAND` came before or after the settling.
  If a dropped side recorded that cell, or reached its record through a shared name, L4 stops with an error that names the cell and both sides, also where a later record would have given the same answer either way.
- **An `ROR` run one side after the other** (above) drops nothing, so a `RECALL` sees what both of its sides recorded.

A contract can be evaluated [in more than one call](#a-run-in-more-than-one-call), with `EVALTRACE` applied to what an earlier `EVALTRACE` left over.
An `ROR` that was undecided at the end of the first call is the same `ROR` in the second: once a side wins there, what the other side recorded in either call is skipped.

## When a breach happened

Every failure a breach names carries two instants.

- **When it took effect.** For a missed deadline, the deadline — or, for an obligation entered after its own deadline, the moment it was entered (see [WITHIN](#within)). For a broken prohibition, the act that broke it. For a `BREACH` written in a `HENCE` or `LEST`, the instant that continuation counts from: the missed deadline under a `LEST`, the act (or a kept prohibition's deadline) under a `HENCE`.
- **When it came to light.** The time of the event that showed it. L4 only learns that a deadline has passed when a later event arrives, so a deadline of 5 that nothing shows until an event at 10 took effect at 5 and came to light at 10.

A compound is breached at the instant its parts' failures took effect, worked out the way the operators read: a `RAND` at the earliest, an `ROR` at the latest, and inside out when they are nested. With `(P MUST x WITHIN 1 ROR Q MUST y WITHIN 10) RAND R MUST z WITHIN 5` and nobody acting, the `ROR` holds until Q's deadline at 10, so the `RAND` is lost at 5, by R — not at 1, because P's miss lost nothing while Q could still act. The failures that fix that instant are the **decisive** ones. The breach report prints the first of them in the usual words, then any others that failed at the same instant, then every failure it names in the order the rule is written (for an `ROR`, only the failures of the sides that decided it; see [RAND and ROR](#rand-and-ror)):

```text
DEONTIC BREACHED:
  party
    NEVERMATCHESPARTY
  who did action
    NEVERMATCHESACT
  at
    10
  surpassed the deadline of party
    P
  who had to do obligatory action
    MUST x
  before their deadline, which was at
    5
  and at the same instant
    Q
      who had to do obligatory action
        MUST y
      before their deadline, which was at
        5
  and the breach names, in order
    P
      ...
    Q
      ...
```

That is `(PARTY P MUST x WITHIN 5) RAND (PARTY Q MUST y WITHIN 5)` with one event at 10. Written the other way round, it reports the same instant and the same two decisive failures; only the order of the lists follows the rule, and the first line names Q. The `at` is when the breach came to light; `NEVERMATCHESPARTY` and `NEVERMATCHESACT` are how a `WAITUNTIL` event prints.

A broken prohibition (`SHANT`, `MUST NOT`) is reported as a violation at the instant of the act that broke it, and not as a deadline that was missed:

```text
DEONTIC BREACHED:
  party
    Tenant
  who did action
    sublet
  at
    3
  violated the prohibition binding party
    Tenant
  who must not do the action
    sublet
  the violation was at
    3
```

That is `PARTY Tenant SHANT sublet WITHIN 10` with the act `sublet` at 3.
A prohibition that takes a `PROVIDED` condition prints it after the action.
In a compound breach, the entries under `and at the same instant` and `and the breach names, in order` word a broken prohibition the same way.

A declared breach, `BREACH BY Tenant BECAUSE "rent unpaid"` after a `WITHIN 30`, has no deadline in its words, so the text ends it with the instant it took effect, which is the deadline, even if a tick at 31 is what showed it (that the text gives that instant and not the tick's is decided by Claude 2026-12-15, pending Meng's review):

```text
DEONTIC BREACHED:
  BREACH
  BY Tenant
  BECAUSE "rent unpaid"
  AT 30
```

A breach that names several parties gives each entry its own `AT`, on the line of its `BY`.
On a dated trace the instant is a date, `AT 2026-07-01, Wednesday`.
The text a person reads says it: the `Result:` of `l4 run`, the editor's message and the REPL.
Only a result that is itself a breach, or a `RAND` or an `ROR` with one in it, says its instant.
Some text does not say it:

- a breach inside a `LIST`, a `JUST` or a record, in the `Result:` of `l4 run`;
- the breach at the end of the evaluation tree that `l4 run` prints under `Trace:`, which prints values as `l4 run --json` does;
- the text of `l4 lts`, which says at what instant the clock stands, the tick that showed the breach, and not when the breach took effect;
- the text of `l4 explore`, whose residuals print as its state keys do.

`l4 run --json`'s `value` and `l4 explore`'s state keys are machine-readable output, so they print the breach without it.
`l4 explore` tells a missed deadline, or a violated prohibition, apart from another by its instant, but it treats a declared breach the same whatever its instant, and did before the `AT` existed.
Putting the `AT` in its state keys would split states that are one today.

`l4 batch` gives the same answer as data: each object in `failures` has `effective` and `observed`, and the breach has the compound's `effective` and `observed` instants and `decisive`, the positions in `failures` of the decisive ones. `anchor` is the position of the one the scalars describe.

### A provisional breach

A `RAND`, or an `EVERY` whose members are still waiting, can be breached while another of its parts is still open, at an instant the trace has not yet gone past.
Then another failure at that same instant may still come to light, and join the decisive ones.
With `(PARTY P SHANT x WITHIN 10) RAND (PARTY Q MUST y WITHIN 5)` and P acting at 5, the trace shows P's breach at 5, but nothing yet shows whether Q missed the same instant; a tick at 6 shows it, and the breach then names P and, at the same instant, Q.
So such a breach, reported before any event later than its instant, is **provisional**, and `l4 run` says so on its first line:

```text
DEONTIC BREACHED, PROVISIONALLY:
```

`l4 batch` and the decision service add `"provisional": true` to such a breach; a breach without the key is settled.
The mark is cautious: a part that is still open marks the breach even when it could not fail at that instant.
A provisional breach keeps its instant: only its decisive failures may grow, and only at that instant; with them, which failure the breach is reported under may change, as a missed deadline is preferred over a `BREACH` written in a `LEST` or `HENCE`.
Once an event later than its instant has passed, a breach is settled, and its instant and decisive failures stay as they are on any longer trace that gives an answer.
An error later in the trace still replaces the breach: the same ruling says the error should be reported beside it, which is not built yet.
Inside an `ROR` run in step, a `RAND` side that is lost and settled while the other side is still open is dropped, with its waiting part, so an error that part would meet later is not reached; when the other side is lost too, or it is the `ROR`'s last side left, it runs on as any `RAND` does.
An `ROR` whose alternatives are both breached reports a provisional breach if one of them was, and is otherwise unchanged.
`l4 lts list` and the norm log do not carry the mark.
This is CSL's distinction between a potential and a settled verdict, ruled for L4 by card S2 of the Semantics Rulings bench on 2026-12-15.
The wording `PROVISIONALLY` and the key's name are not ruled.

### A run in more than one call

`EVALTRACE` applied to what an earlier `EVALTRACE` returned goes on with the contract.
The answer of a first call does not show everything the contract still holds, but the second call has it:

- **After a breach, the duties that were still running.**
  With `(PARTY P MUST x WITHIN 1) RAND (PARTY Q MUST y WITHIN 5)`, a first call that ends at 2 answers that P is in breach.
  A second call with a tick at 6 names Q's failure in the breach's list as well, as one run over both ticks does.
  The breach keeps its instant, and its decisive failures too unless the first call marked it as provisional.
  The same goes for an `EVERY … ONCE ALL HAVE` with no `LEST` of its own that has failed while some of its members are still waiting.
- **What an `EVERY … ONCE ALL HAVE` waits for, and what follows it.**
  The answer shows the members who have not acted.
  The second call also has the group's `HENCE` and `LEST`, its own deadline, and who has acted and when, so the join or the `LEST` can come in any call.
- **The failed side of an `ROR`, while the other side could still fail at the same instant.**
  The first call answers with the side that is still open.
  If that side turns out to have failed at that same instant, the second call blames both sides.
- **When a waiting duty is due.**
  A deadline is a date, and does not move because the second call starts late.
  With `PARTY P MUST x WITHIN 5` and a first call that ends at 2, P must act by 5, whether the second call starts at 2 or at 4.
  A late start reveals nothing by itself: a missed deadline shows when an event comes, as in one run.
- **When a waiting duty began.**
  `WITHIN 12 OF THE ARMING` counts from the start of the duty in the first call, and not from the start of the second call.
  A duty that began after its own deadline fails when it began, whichever call brings that to light, and its `LEST` counts from then.
- **Who acted last.**
  A `RECALL` that names no owner reads the record of the party whose act, or whose missed deadline, led to the duty that asks.
  For a duty that was waiting when the first call ended, that is the same party in the second call.
- **Which side of an undecided `ROR` made a record.**
  Once the other side wins, in any call, a `RECALL` skips it ([RAND and ROR](#rand-and-ror)).
- **What the two sides of a `RAND` or an `ROR` have read and recorded.**
  The check on two sides reading each other's records (below) goes on with it, so it stops the second call where it would stop one run.

While anything is still waiting, a second call cannot start earlier than the first call ended: it stops with an error that says so.
So does a side of a `RAND` or an `ROR` that was left by a call which ended after the compound starts.

The first call's answer can instead be written as the `HENCE` or `LEST` of another rule.
Its duties then begin when they are reached there: a duty with 3 days left has 3 days from that instant.
`THE DEADLINE`, `THE ARMING` and `THE JOIN` in what is left are still those of the first contract, moved by as much.
The `HENCE` of a `RECORD` or a `COMMIT` counts as such a next step too.
A date in its window stays that date: `BEFORE (DATE_FROM_DMY 30 6 2026)`, an `AFTER` with a date, and a `WITHIN 10 OF` a date or an instant.
A date worked out from `THE ARMING` is not one, and begins again.
While a window that opens on a date is still closed, days counted `OF THE ARMING` stay with the date; once it has opened, they begin again, and the opening is not kept.
If the date has passed when the duty is reached, a `MUST` fails there (a `SHANT` is kept, a `MAY` lapses), and a note says why, as for any duty that is entered too late.
`jl4/examples/ok/rand-final/reused-date.l4` shows both.
If the answer is a breach and it is reached before the first call ended, it is only what it prints, and has none of the running duties or failed sides above.

The answer does not say which duties are still running behind a breach.
`l4 explore` does, for a contract explored from its own start ([A breach with a part still waiting](explore.md#a-breach-with-a-part-still-waiting)).
For a contract that is itself the answer of an earlier call, it names those duties as untried and exits 2, because it cannot tell what they ask.

An error in the second call replaces a breach that the first call reported, as an error later in one run does (see [A provisional breach](#a-provisional-breach)).

Two things can still differ between one run and two calls, so run all the events in one call where a contract uses either of them:

- **An `ROR` that runs one side after the other**, because a side reads an input that is not known (a side that can reach a `REFUSE`, make a record or hold an `EVERY … ONCE ALL HAVE` does not make it so).
  One run takes the left side through all the events before the right side begins, and two calls do so for the events of each call.
  So one run can stop at an error on the left side where the first call has already answered from the right side, and the check on two sides reading each other's records can stop one of them and not the other.
- **A leftover that is used twice**, as two sides of a `RAND` or in two runs of one `#EVAL`.
  Only the first use goes on with what the sides of its `RAND`s and `ROR`s recorded and read.
  For the second they are new, so it skips nothing that a losing side recorded before.
  A question counts as a use: if a `PROVIDED` runs a leftover on to ask what an act would do, and a side of its `ROR` wins there, a `RECALL` skips what the other side recorded, as if the act had been done.
  The same goes for a leftover that becomes a side of a `RAND` or an `ROR` after its own run was made for something else.

`EVALTRACE` takes its start and its events' times as numbers: for a contract with dates, write the dates of a first call with `DATE_SERIAL`, and the second call can be a dated `#TRACE`.
A dated `#TRACE` cannot go on from a first call that counted in plain numbers, and stops with an error.

`jl4/examples/ok/rand-final/two-calls.l4` runs each case that is kept, once in one call and once in two or three.

What this does **not** promise:

- **An answer for every rule whose operands read each other's records.**
  The verdict does not depend on the order of the operands when they only make and miss deadlines, or when the only records they read are ones made before the `RAND` started or on their own side.
  When one side of a `RAND` reads a record the other side makes (a `RECALL` of a `RECORD` or `COMMIT` made in the other side's `HENCE`), L4 runs the two sides in step, against one shared ledger: for each event of the trace, first the deadlines that it shows have passed lapse on both sides, in the order they passed, and then the event is offered to the left side and to the right, before the next event is offered to either.
  So a read sees every record the other side made at an earlier instant, and none it made at a later one, whichever side is written first.
  The members of an `EVERY` are run the same way, as the sides of a `RAND`.
  Two cases are still refused: evaluation stops with an error instead of answering, and the error names the record, both sides and the instant of each.
  The first is a read and a record made at one instant while the two sides take one event, because nothing says which of the two happened first.
  The second is a `RECALL` on one side at the instant the other side's `ROR` settles, or a shared name brings a record back, so that what the `RECALL` sees of that cell may change (see [RAND and ROR](#rand-and-ror)).
  Two records of one cell are stopped the same way, even when nothing inside the `RAND` reads the cell, because `l4 run`'s listing and an `l4 explore` property read the cell's last entry afterwards.
  One is two sides recording different values at one instant; the same value on both sides is fine.
  The other is a side recording a cell for an earlier instant after the other side recorded it for a later one, which happens where an `EVALTRACE` is given its events out of time order, and beside an `ROR` run one side after the other.
  A side can run another contract with `EVALTRACE`, for a value it records or in a `PROVIDED`: for the other side, what that run reads and records is read and recorded when the side runs it, whatever the times inside the run (assumed, not ruled).
  A side that goes on with what an earlier `EVALTRACE` left over keeps the times of that earlier run, unless it needed that run's answer for a value or a condition first.
  After two records of the same value, a `RECALL` made at a later event is answered and gives that value, unless one of the other cases here refuses it.
  A `RECALL ALL` made at a later event lists both records when they are made on the two sides of a `RAND` (and by the members of an `EVERY`, which run as its sides: assumed, not ruled): each side's record is a record, so two copies of one rule that take the same event leave two entries, and a count over the list counts both (ruled by Meng on 2026-12-24: two records, one on each side of an "and").
  To count the event once, record it on one side only; to keep two copies of a rule apart, number them (a charge number in the act), so that each takes only its own.
  Where the two records are made on the two alternatives of an `ROR`, a `RECALL ALL` is still refused unless the trace puts them in time order, and the message says so and what to do (assumed, not ruled).
  Two sides that would record different values at one event cannot get round the error by each reading the cell first and recording it only when it is empty, because that read and that record are made at one instant, which is the first case above.
  Record the value on one side only, or make the two sides record the same value.
  An `ROR` run one side after the other (see [RAND and ROR](#rand-and-ror)) on one side of a `RAND` goes over events the other side has already taken (the `ROR`'s right side), so a read and a record between it and the other side, or a read and a settle, are ordered by their instants alone, and refused at one instant.
  A `RAND` is run in step under `#EVALTRACE`, in the REPL and in a decision-service request for a full trace too, so they give the answers `l4 run` gives; the trace then shows the `RAND`'s stream and its value but not its sides' own steps, and a part of an event that only the sides looked at prints as `(...)`.
  An `ROR` run one side after the other runs its left side over the whole trace before it starts the right one, so a read on one side could see a record from its future or miss one from its past; evaluation stops with the same error when what a read saw depended on that order.
  It stops even where the `ROR`'s answer would have come out the same, as when the right side is fulfilled before the left side's read, because L4 would have to keep running the other alternative to know, and it does not do that yet.
  Once such an `ROR`'s left side is fulfilled, L4 does not run the right side at all, so a record the right side would have made is never made; written the other way round, that side would run first and could make it.
  The same holds for any `ROR` whose first side is already fulfilled before the first event.
  So when a read on another side, in the left side itself or on the other side of a `RAND` around the `ROR`, could have seen such a record, evaluation stops with the same error, naming the side L4 did not run.
  That is a guess: L4 counts every record the unrun side could reach through the rules it uses, even one behind a branch it would never have taken, so it can stop a rule whose answer would have been the same; a read made before the `ROR` started is never stopped this way.
  `l4 explore` does not say a property holds over a step that was refused (see [`l4 explore`](explore.md)).
  `l4 check` warns beforehand where the two sides of an `ROR` can reach a read and a write of one record, and where one side of a `RAND` or an `EVERY` reads a record that the other side makes in an `ROR`'s right side, through rules defined in the same file; it does not follow rules imported from another file, which only the error at run time catches, and it does not warn about a `RAND` or an `EVERY` otherwise, except as the next sentence says.
  It also warns (`lint/same-rule-on-both-sides`) where the same rule, with the same inputs as written, stands more than once in one chain of `RAND`s and makes a record: each copy takes every event and makes its own, so the ledger holds one record for each, and a `RECALL ALL` lists them all.
  That warning follows rules defined in the same file only, takes the operands as written (a wrapper rule, another spelling of an input, or copies in two different chains are not seen), does not see a rule that starts itself again through a `HENCE` (that is the warning `lint/starts-again-beside-open-sides`, described in [Rules that start themselves again](rules-that-start-themselves-again.md): a tally written as a `RAND` of charging, paying and booking that calls itself runs, and counts every record of every copy), and counts a record behind a branch that cannot run, as the warning above does.
  To write such a rule, make the record before the compound starts, or make it on the side that reads it.
  A rule with no inputs that reads a record is read again once the record has changed, so each use sees the record as it stands then, as a `RECALL` written where it is needed would.
  A read made again is checked as any other is.
  While nothing has been recorded since its last use, the rule keeps its answer, and a use that is given that answer is checked as well, as the `RECALL` written where it is needed would be, so inside the two sides of a `RAND` or an `ROR` it is refused where that is refused, whichever side comes first.
  A rule that also records is worked out once, so that its record is made once, unless it stands for a step of a contract: see [A record in a name that stands for a step](#a-record-in-a-name-that-stands-for-a-step); its reads are checked at every use all the same.
  A `RECALL` that names no owner reads the record of the party who is acting, so such a rule gives each party its own answer, as the `RECALL` written where it is needed would.
- **That an `ROR`'s operands both run.** Once one alternative is fulfilled, the other is not run further, so a `RECORD` it would have made is not made.
  A read inside the rule that could have seen such a record stops evaluation (above), but what reads the ledger after the rule has run does not: `l4 run`'s listing and an `l4 explore` property see no such record, although with the alternatives written the other way round they might.
- **The decision service's answer.** `jl4-service` reports the same breach without the new `effective`, `observed` and `decisive` fields: `l4 batch` carries them, and `l4 run` prints the decisive failures. It does carry `provisional`.

## Related pages

- [Regulative rules](README.md): the parts of a rule and `#TRACE`
- [AFTER](AFTER.md): the window's opening edge, and the two readings of a two-edged window
- [EVERY](EVERY.md): one obligation for every member of a group
- [DEONTIC](DEONTIC.md): the type of rules, and how they are evaluated
- [How obligations unfold](../../concepts/legal-modeling/regulative-rules.md): the model behind deadlines and events
