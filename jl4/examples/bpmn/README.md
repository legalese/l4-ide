# BPMN export fixtures

Golden inputs for the BPMN 2.0 exporter (`L4.Bpmn.IR` / `L4.Bpmn.Lower` /
`L4.Bpmn.Emit`), exercised by `jl4/tests/BpmnExport.hs`.

The exporter runs over the **regulative** layer only — `PARTY p MUST a WITHIN d
HENCE … LEST …`, extracted to a state graph by `L4.StateGraph`. That layer
genuinely _is_ a transition system, so drawing it as one says nothing the source
did not. Predicates are a different matter, and belong to the ladder; see
`doc/concepts/language-design/logic-not-flowcharts.md`.

| Fixture           | Covers                                                                                                                                       |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `offering.l4`     | Three parties, a four-way `RAND` (concurrent obligations with different bearers), two `SHANT`s, timer boundary events, a breach terminal      |
| `handover.l4`     | A deadline that is a _name_ (no timer, no invented duration), a `RAND` and a `ROR`, and four permissions whose deadlines are drawn as lapse arms |
| `consultation.l4` | The only one that draws a converging parallel gateway: a `RAND` of deadline-free permissions, one branch of which is a chain                  |
| `../canon/us/regcf/regcf.l4` | The real 992-line Reg CF corpus — **three** rules, so three golden pairs (`regcf-reporting`, `regcf-advertising`, `regcf-resale`): a renewing obligation drawn as a loop, `IF`-headed duties with guarded gateway arms, named deadlines, two prohibitions. Read from `examples/legal/`, not copied here — see below |
| `tenancy.l4`      | A quantified obligation (`EVERY`) under each join — **three** rules, so three golden pairs (`tenancy-barrier`, `tenancy-fork`, `tenancy-fork-beside-party`): a multi-instance **task** for the barrier and a multi-instance **sub-process** for the fork, `P-CAST` on both. The witness that a barrier and a fork export differently, and since 2026-09-19 that they are not the same graph with a different label. The third rule is a fork beside a `PARTY` obligation in a `RAND`, both `LEST BREACH`, which is the case where the shared breach terminal must stay an error end for the party while the fork gets a plain one of its own; see below |
| `option.l4`       | A single `PARTY … MAY` whose `HENCE` is another party's obligation: the one shape in which a permission's lapse and its `HENCE` have different destinations. The witness that the lapse arm ends the rule fulfilled instead of creating the seller's duty; see below |
| `modals.l4`       | The other modal × join cells — **six** rules, six golden pairs (`modals-*`): a `SHANT` barrier completing on the first act, a `MAY` barrier whose lapse goes to fulfilled, their fork twins, and the two-deadline shapes. Cut after the 2026-09-15 review found the marker inverted two of these and nothing exercised them |

## The Reg CF goldens are cut from the corpus itself

The three `regcf-*` golden pairs are exported from
`jl4/examples/canon/us/regcf/regcf.l4` — the real 992-line formalisation of 17 CFR
Part 227 — not from a fixture beside it:

```
$ l4 export bpmn jl4/examples/canon/us/regcf/regcf.l4 \
     --rule "ongoing reporting obligation" --fidelity-report
```

Until 2026-07-27 that command failed with "No regulative rules found in module",
because `L4.StateGraph.findRegulativeExpr` descended through `Where` and `LetIn`
but not `IfThenElse`, and all three of the corpus's duties are `IF`-headed — the
CFR writes its guard outside the duty ("**unless** such securities are
transferred: …"). A hand-written `regcf.l4` lived here as the workaround, with the
guard hoisted into `PROVIDED` and the reporting spine rewritten as a `ROR`.

**That file is deleted.** It was a second source, and it had drifted from the
corpus on its first commit: it re-declared three deadline constants, renamed four
predicates, dropped the statutory chapeau, invented two `LEST` breach clauses the
CFR does not contain, and — because a `ROR` arm needs an obligation to hang a
`PROVIDED` on — silently dropped the annual cycle's base case, so the shipped
diagram asserted a duty the corpus discharges. Citation is not a drift control;
projection is.

Three things the extractor learned in the process, all visible in the goldens:

- **`IF`/`ELSE` over regulative arms is a guarded `OneOf` junction.**
  `guardedIfBranches` peels the chain, conjoining each arm's condition with the
  negation of every condition above it, so the branch set stays exhaustive and
  mutually exclusive by construction. `regcf-reporting.bpmn` has **three** arms,
  including the one that imposes no duty at all.
- **A `HENCE` back into the rule being extracted is a loop.** It is an `App` with
  arguments, which used to fall through to "unknown target" and produce a dead-end
  state named `next`; `P-CYCLE` could not fire because there was no cycle in the
  graph to detect. A `HENCE` into any named rule of the module, the rule itself
  included, now lands on that rule's memoised state (`wireTarget`, since
  2026-09-16; the memo is per path, so the two branches of a `RAND`/`ROR` each
  draw their own copy of a rule both name), and `P-CYCLE` fires.
- **A junction's branch edges carry their guards.** `Lower.hs`'s `branches` passed
  `Nothing`, so an exclusive gateway drew a free choice and the condition landed on
  the flow *out of the task* — the diagram read "pick an arm, do the work, then test
  what decided it". The guards are now `conditionExpression`s on the branch flows,
  and the new `P-BRANCHGUARD` note records what BPMN still cannot say about them:
  that they exhaust the cases and cannot overlap.
- **A guarded gateway delegates to DMN.** Since 2026-08-02 (`PROCESS-TRACK.md` §8.3)
  a gateway whose guards resolve to decisions in the *emitted* DMN gets a
  `<businessRuleTask>` in front of it naming `(namespace, model, decision)`, and its
  outgoing flows test that decision's answer instead of restating the L4 guard —
  which moves to each flow's `<documentation>`. All three `regcf-*` goldens are wired;
  `offering`, `handover` and `consultation` have no guarded gateway and are unchanged.
  `P-BRANCHGUARD` is replaced by `P-DMNWIRED` where the wiring succeeds, and joined by
  `P-NODMN` where a DMN was available and the gateway still could not be wired.

Three directories of `.bpmn`, read by `etc/check-bpmn-soundness.selftest.mjs`:

| directory   | what it holds                    | required verdict                             |
| ----------- | -------------------------------- | -------------------------------------------- |
| `expected/` | exporter goldens, reproducible byte-for-byte by `l4 export` | SOUND       |
| `sound/`    | diagrams the gate must **not** flag — hand-written, plus one captured emission | SOUND       |
| `unsound/`  | hand-written and historical diagrams the gate **must** catch | UNSOUND, on a named property — an `S`, a `STRUCTURE` or a `FIDELITY` |

## A quantified obligation is multi-instance — a task, or a whole scope

`tenancy.l4` is the reference page's own pair (`doc/reference/regulative/every-run-example.l4`)
with the traces left out. Until 2026-09-15 the two rules exported to byte-identical XML and a
byte-identical fidelity report, because `L4.StateGraph.extractDeonton` never read `Deonton.join`
— the fix is recorded in `specs/todo/EVERY-EACH-QUANTIFIER-SPEC.md` §2.5. What they export to now:

- **The activity carries `<multiInstanceLoopCharacteristics isSequential="false">`** with no
  `loopCardinality` — an `EVERY`'s cast is fixed only when the rule runs, and a count would be
  invented — but it does carry a `loopDataInputRef`, because naming a variable an engine must fill
  is a request rather than a claim. The variable is `<rule>_<member>_cast`, declared as a
  process `<property>`, wired in through an `<ioSpecification>`. The member variable is in the name
  because a rule can hold more than one `EVERY` with different rolls, and a name taken from the
  rule alone gave both of them one variable — well formed, and an engine would have armed both
  casts from one list. **Not a `<dataObject>`**, which is the
  vanilla spelling and which bpmn-moddle accepts silently while jBPM refuses to parse the file at
  all (measured 2026-09-19, both spellings). `P-CAST` (advisory) says what to seed it with, and
  warns that the roll is not the cast: `EVERY Tenant t IN tenants` binds tenants, so seeding the
  variable with a list that also holds the landlord starts a run for somebody the rule does not
  bind. Both files are now `errors=0` under jBPM, where until 2026-09-19 they were class (d),
  REJECTED, on _ForEach has no collection expression_.
- **A `MUST` barrier (`ONCE ALL HAVE`) needs nothing more.** A parallel multi-instance activity
  fires its outgoing flow once, when the last instance completes — that _is_ the barrier, and the
  documentation on the task says so. **Not so for the other modals**, which the review of
  2026-09-15 caught: a `SHANT` completes on the _first_ instance (`completionCondition
  nrOfCompletedInstances >= 1`, read off R-Q5 — one act is the breach; `P-PROHIBITION-FIRST`), and
  a quantified `MAY`'s lapse — under either join — is a LEST arm to Fulfilled in the state graph,
  so the lapse never routes where `HENCE` routes: a resolution
  that did not pass creates no duty to publish it, and under a fork the continuation arises only
  from a member's act, never from a lapse (measured 2026-09-16; a first cut drew the fork the
  other way on the review's word). `modals.l4` pins every cell.
- **The fork (`UPON EACH`) is a `<subProcess>`, and that is new on 2026-09-19.** Until then it was
  the barrier's drawing with two notes attached — `P-FORK` (the continuation fires once, for the
  group) and `P-FORK-CANCEL` (the timer cancels every instance, so a continuation a member had
  already earned was never drawn as arising). Both are now **discharged**: the member's act, its
  deadline and its whole continuation are enclosed, the marker is on the box, and each member gets
  their own copy. `P-FORK` survives only as a refusal — `addForkScope` files it, naming which check
  failed, when it declines to enclose a continuation it cannot (one shared with a path outside the
  fork, one leaving for a third destination, more than one entry).

  Three things follow from enclosing rather than marking. The continuation is per member. The
  timer is per member. And an **empty cast** draws correctly: a multi-instance activity over an
  empty list completes at once and takes its outgoing flow, which is right for a barrier ("all zero
  have acted" is vacuously true) and MANUFACTURED an obligation for a flat fork. `P-FORK`'s old
  wording never reached that case — it is an n≥1 framing, and at n=0 the loss ran the other way.

  A breach inside an instance is an **escalation end**, caught by a **non-interrupting escalation
  boundary** on the box. Not an error end: errors are fixed interrupting in BPMN 2.0, so one
  tenant's breach would cancel every other tenant's obligation. Measured under jBPM 7.74.1 before
  the shape was built, and again on the emitted golden after.

  **And the top-level end that escalation reaches is a PLAIN end, which is the same argument one
  step out and which the first cut of this branch got wrong.** An error end event ends every active
  thread in its process — including the instances still running — so a breach that had correctly
  escaped one instance without interrupting its siblings killed them one flow later. The loss was
  not discharged, it had moved one hop, and the emitted file said otherwise in its own
  `<documentation>`. Measured: with the error end, `tenancy-fork` at two instances had **121
  markings that could complete only by terminating**, and `modals-may-fork` 108; with it demoted,
  zero. The barrier goldens have one or two either way, because a barrier failing as a group IS the
  rule. Found by the concurrency review, not by the gate — which reported the number on every run
  under `info`, where nobody was reading it.

  Two notes come out of that: `P-FORK-BREACH-UNMARKED` (advisory — the end is still named Breach
  and still reached only by a breach, but carries no machine-readable error marking) and
  `P-FORK-VERDICT` (lossy — the rule's verdict is the fold over the members, and BPMN cannot make
  the group's terminal depend on it without inventing data, so the terminal is named
  "every run has ended" and the fold is declined rather than drawn wrongly).

  Two earlier reporting gaps, measured 2026-09-16 and fixed the same day (`d544ed22`), are still
  worth knowing: a `MAY` fork with a continuation (`modals-may-fork`) had its lapse timer drawn
  into the chair's `MUST Publish`, which the runtime never does (`ok/every/run-modals.l4` §7:
  nobody approves, the chair publishes late, FULFILLED). The state graph draws a fork's lapse as a
  LEST arm to Fulfilled, as the barrier's has since 2026-09-15.

  New in the fork's place: `P-FORK-JOIN` (lossy — a sub-process regroups at its end and a fork
  does not; immaterial while each continuation ends inside its own instance, material the moment
  one feeds shared downstream flow) and `P-FORK-LANES` (advisory — a lane may only name the flow
  elements of its own process, so the parties inside the box have no bands).
- **A deadline written only on the join line arms the boundary timer** (`memberDeadline` in
  `L4.StateGraph`, mirroring the evaluator). When the act has a deadline of its own, that one is
  on the timer and the join line's is reported undrawn as `P-JOIN-DEADLINE` (lossy).

## A permission's lapse is its own arm

`option.l4` is an option to purchase. Exercise it and the seller owes a transfer; let it expire and
nobody owes anything. Those are two destinations, and which one you reach is decided by the
deadline:

```
PARTY  theBuyer
MAY    Exercise (EXACTLY theBuyer)
WITHIN 30
HENCE  (PARTY theSeller MUST Transfer (EXACTLY theSeller) (EXACTLY theBuyer) WITHIN 14)
```

The emitted diagram hangs an interrupting timer on the buyer's task and sends its arm to the
**Fulfilled** end event, while the task's own outgoing flow goes on to the seller's obligation:

```
<bpmn:boundaryEvent id="Boundary_0" name="after P30D" attachedToRef="Task_0" cancelActivity="true">
  <bpmn:documentation>the permission lapses: it is not exercised within 30, so the rule ends fulfilled</bpmn:documentation>
<bpmn:sequenceFlow id="Flow_Task_0__Task_1"     sourceRef="Task_0"     targetRef="Task_1" />
<bpmn:sequenceFlow id="Flow_Boundary_0__End_2"  sourceRef="Boundary_0" targetRef="End_2" />
```

Until 2026-09-17 it drew the timer's arm into `Task_1` instead — the seller's obligation — so the
file said that a buyer who let the option expire obliged the seller to transfer the shares anyway.
The cause was upstream: `L4.StateGraph` emitted no `LEST` edge for a single-party `MAY`, so the
exporter had nothing to follow and synthesised a timer of its own, routed "wherever `HENCE` lands".

It survived every golden in this directory because no other fixture has the shape. A permission
with no `HENCE`, or with `HENCE FULFILLED`, sends both arms to the same end event — `handover`'s
four permissions all do — and there the guess is invisible. That is why this file exists: it is
small, it is the only fixture where the two arms disagree, and it is the one that would go wrong
again first.

It is also the second file here that jBPM compiles and runs without an objection (the other is
`consultation`); every `EVERY` golden is still refused for its missing collection, which is what
`P-CAST` predicts.

## What can be joined, and why so little of it

`consultation.l4` exists because the other two decline, for two different and
correct reasons — and without a positive case, a regression that stopped this
exporter drawing joins **at all** would leave every golden byte-identical.

Two independent conditions have to hold before a converging parallel gateway is
drawn, and between them they rule out most of what anyone would actually write.
The full enumeration is `"the boundary of what can be joined"` in
`BpmnExport.hs`; the summary is:

- **Every branch must stop at the same single state.** L4 gives every `MUST` a
  `LEST` to `BREACH` whether the drafter writes one or not, so **an obligation
  branch never joins** — it stops in two places and its siblings do not share
  the second. This is why `offering.l4` gets a split and no join.
- **Every branch must arrive exactly once, unconditionally.** A `WITHIN` on a
  permission becomes a lapse timer, which is a second and mutually exclusive
  arrival; an explicit `LEST` that rejoins the happy path is another; a
  `PROVIDED` guard makes the arrival conditional, which on an incoming flow of a
  parallel gateway is a spec violation outright. This is why `handover.l4` gets
  a split and no join.

So in practice **a joinable `RAND` is a `RAND` of deadline-free permissions**,
and any regulative model with deadlines in it — which is to say any realistic
one — is drawn as a fork without a join, with `P-NOJOIN` saying so. That is a
real limitation of what this exporter draws today and it is stated here rather
than left for a reader to infer from two goldens that both decline. Whether it
can be relaxed is an open question recorded in the PR, not a settled one.

## From the CLI

Track **S0** is wired, and "exactly as `l4` would write it" below is now literal
rather than aspirational — both goldens for each fixture are reproducible
byte-for-byte through `l4 export`, from a repo checkout with `jl4/` as the working
directory:

```sh
l4 export bpmn offering.l4 -o /tmp/offering.bpmn --fidelity-report
diff /tmp/offering.bpmn          expected/offering.bpmn
diff /tmp/offering.fidelity.txt  expected/offering.fidelity.txt

# the Reg CF trio, from the corpus in examples/legal/ rather than from here
l4 export bpmn ../canon/us/regcf/regcf.l4 --rule "ongoing reporting obligation" \
   -o /tmp/regcf-reporting.bpmn --fidelity-report
diff /tmp/regcf-reporting.bpmn         expected/regcf-reporting.bpmn
diff /tmp/regcf-reporting.fidelity.txt expected/regcf-reporting.fidelity.txt
```

Without `-o` the XML goes to stdout and the report to stderr, so a redirected
document stays a document. A one-line tally of the losses goes to stderr whether or
not `--fidelity-report` was passed.

Two flags are specific to this side:

- `--rule NAME` picks which regulative rule to draw. A BPMN document holds exactly
  one process and `renderBpmn` writes its own XML prolog, so a file with more than
  one rule is refused rather than concatenated; the refusal names the candidates.
- `--deadline-unit=days|refuse` is the `DeadlineUnitPolicy` knob. `days` (the
  default) reads a bare `WITHIN 30` as `P30D` and records `P-DEADLINE-UNIT`;
  `refuse` emits no timer at all and records `P-DEADLINE`. A calendar period
  (`WITHIN 2 days`, with `IMPORT periods`) carries its own unit, so the policy
  does not apply to it; see `doc/exports/dmn-bpmn.md`.

Each fixture produces two goldens under `expected/`:

- `<name>.bpmn` — the XML, exactly as `l4` would write it. Openable in Camunda
  Modeler as-is.
- `<name>.fidelity.txt` — what BPMN could not carry, naming the specific element
  that lost it. The report type is `L4.Interchange.Fidelity`, shared with every
  other interchange backend so the CLI has one shape to render rather than one
  per target. Codes `F1`–`F6` are losses of the notation and cannot be fixed by
  writing more Haskell — `F6`, added 2026-09-21, is the newest: a barrier's breach
  end event cannot carry the LIST of members the rule blames, and where other arms
  end at that same event the note names them and the lane each sits in — another
  party's promise, or a second group obligation, in which case it does not even
  say which group; codes `P-…`
  are this exporter's own doing — an
  approximation it made (`P-DEADLINE-UNIT`), a gateway it declined to invent
  (`P-NOJOIN`), a guard it could only write as opaque text (`P-BRANCHGUARD`), a
  guard it handed to DMN instead (`P-DMNWIRED`) or could not (`P-NODMN`), or a
  shape the `StateGraph` types permit that BPMN has no honest drawing for at all
  (`P-MULTI-HENCE`, `P-JUNCTION-OBLIGATION`, `P-CYCLE`).
  (DMN uses `D-…`, so a combined report never confuses the two.)

## Checking the XML is really importable

`bpmn-moddle` is the library `bpmn-js`, and therefore Camunda Modeler, reads
BPMN with. Nothing is added to `package.json`:

```sh
npx --yes --package=bpmn-moddle@10 node etc/validate-bpmn.mjs \
  jl4/examples/bpmn/expected/*.bpmn
```

It reports parse errors, moddle warnings, unresolved references, boundary events
without a trigger, and any flow node or sequence flow missing its diagram
interchange. All six goldens parse with zero warnings.

A third checker answers the question neither of the other two can — **does the
`businessRuleTask` point at a decision that exists?** Zero install, zero
dependencies, and it needs the DMN as well as the BPMN:

```sh
node etc/check-bpmn-dmn-refs.mjs jl4/examples/bpmn/expected/*.bpmn \
                                 jl4/examples/dmn/expected/regcf-corpus.dmn
```

A dangling reference is a hard error, never a warning: it is the one defect this
linkage can have that a reader cannot see, since the diagram still draws, the file
still parses, and the delegation silently does nothing. Being handed no `.dmn` at
all is also an error — with nothing to resolve against, every reference would
"pass" vacuously. `etc/check-bpmn-dmn-refs.selftest.mjs` proves it can still fail.

**It is not evidence that the diagram is right, and must never be cited as
such.** It checks well-formedness, and well-formedness is exactly what a wrong
diagram has: it passed an inverted prohibition, a converging gateway that
deadlocked, four dropped `WITHIN` windows, and twelve edges drawn straight
through unrelated nodes, all at zero warnings, while the Haskell suite was green
at 1581 examples. Run it to catch a regression in the XML; read
`BpmnExport.hs` for whether the XML says what the rule says.

## Checking the diagram can actually finish

A parser cannot see a process that never completes, so there is a second and
independent check that plays the token game instead of reading the tags. Zero
install, zero dependencies, no network:

```sh
node etc/check-bpmn-soundness.mjs jl4/examples/bpmn/expected/*.bpmn
node etc/check-bpmn-soundness.selftest.mjs   # asserts both directions
```

It translates the process to a workflow net — places are sequence flows, plus
one "this activity is running" place per activity carrying a boundary event —
and explores every reachable marking. Four properties, in van der Aalst's
vocabulary: **S1** option to complete, **S2** no deadlock, **S3** no dead flow
node, **S4** safe. All six goldens pass all four — and a fifth, structural check
now rides alongside them; see `unsound/mislabelled-gateway-direction.bpmn`.

**S3 is about wiring, not about triggers, and the difference matters.** A node
is dead to this checker only when no run can reach it. A conditional boundary
event whose condition nothing will ever satisfy is *reachable* — an engine may
fire a conditional boundary non-deterministically — so S3 passes and should.
`regcf-advertising.bpmn`'s `Boundary_2`, named "unreachable: no WITHIN", is
exactly that shape: the prohibition sets no deadline, so nothing discharges it,
and the token game has nothing to say. It is the **fidelity report** that records
the loss, as `P-DEADLINE` on that node. Do not read a SOUND verdict as "every
node can actually fire".

Two things it deliberately does not do. It does not use `bpmn-moddle`, so a
disagreement with `validate-bpmn.mjs` about what the graph even is shows up
rather than being inherited. And it does not demand *proper completion* in the
WF-net sense of one token in one sink: BPMN completes when every token has been
consumed, several end events may each consume one, and the fork-without-join
that `P-NOJOIN` describes is precisely that shape. Peak concurrent tokens is
reported as information — `offering.bpmn` peaks at four, by design — and, since
2026-09-21, is half of one hard rule; see below.

### A terminating end beside concurrency owes a declaration

There is a third class of finding, printed as `FIDELITY`, and it is the one rule here that is not about the token game at all.

**Where an end event stops the whole run AND can measurably throw away a token something else was still holding, the file must carry a fidelity note saying so.**
Otherwise the check FAILS.

Terminating is a legitimate way to complete, so S1–S4 all pass on a diagram where one branch's `BREACH` cancels duties its siblings had already earned — and for four goldens they did, for four days, while the gate said so on every run under a severity nobody triages:

```
info  121 marking(s) can reach completion ONLY by terminating
```

That is `fcd7ecb2c`'s own account of how the defect was found: not by the gate, by a reader asked specifically about concurrency.
A gate that tells you the truth in a class nobody reads is not finished, so the observation is now a rule.

#### "Can measurably throw away" is measured per end event, not read off `peak`

The first version of this rule fired when the net's PEAK concurrency exceeded one token, anywhere.
That is an over-approximation, and the review of 2026-09-21 found what it costs: it does not ask whether the concurrency and the terminate ever MEET.
Put one ordinary obligation in front of `consultation.l4`'s joinable `RAND` and the exporter emits a diagram that peaks at two tokens whose breach boundary hangs off the task BEFORE the split — so the terminate can only ever fire while it holds the last token, and it discards nothing.
The old rule failed that file, and nothing its author could write would have fixed it: the exporter writes no `P-NOJOIN` when the join was drawn.
`sound/terminate-upstream-of-split.bpmn` is that emission, checked in with its real sidecar.

What the script does now, per terminating end event, is take the maximum over every reachable marking in which that end event can fire of "tokens in this marking, minus the one it consumes" — and it prints the answer either way:

```
info  End_6 "Breach" can only fire while it holds the last token in flight, so it
      discards nothing and owes no declaration
```

#### What counts as the declaration

One channel: the `<name>.fidelity.txt` beside the file, where the note must be filed **`lossy` or `blocking`** and must be filed **on the terminating end event itself, or on a junction that accounts for the WHOLE loss** — a fork that made every one of the discarded tokens concurrent with that end event.
Which forks those are is computed, not guessed: `forkAnalysis` in the checker walks the net's own transitions, and a fork qualifies only when the discarded place and the place the terminate consumed are reachable from two different branches of it.

The element test is the discriminator, and it took three attempts:

1. **The end event's name anywhere in the note text.** Vacuous: every terminating end in this corpus is named "Breach" and the exporter's prose says "breach" constantly, so a `lossy` note filed against an unrelated element passed.
2. **Any element the loss TOUCHES.** Still vacuous where it mattered. On a fork inside an unjoined `RAND` the loss touches 12 of the file's 15 flow nodes, so the one true `P-NOJOIN` about the `RAND`'s branches exempted a completely different loss — one member of a cast cancelling another member.
3. **A junction that accounts for the whole loss, or the end event.** What is in the tree now.

**Severity is the second narrowing**, and it is doing work of its own: a declared loss IS a loss, and an `advisory` note is by its own definition one that forfeits nothing.
This is what keeps `P-FORK-BREACH-UNMARKED` from answering the question — it is filed on exactly the right element and matches the wording, and it is `advisory` because it describes the `errorEventDefinition` its end event does NOT carry, which is a counterfactual and not a declaration.

**The phrase list is a third and weakest filter, and is no longer the discriminator.**
Measured 2026-09-21 by replacing the matcher with one that always succeeds and re-running `etc/check-bpmn-soundness.selftest.mjs`: 0 failures, no verdict moves on any of the 31 committed `.bpmn` files.
Before the element test became structural, that same mutation turned both red fixtures green.

#### A cross-instance loss can only be declared on the end event

When the junction is a multi-instance sub-process's own multiplicity, the token thrown away belongs to **another member's run** — and no element in a BPMN file names one member's run.
The sub-process id names the drawn box, which is what the exporter's notes on it are about: `P-CAST` is the cardinality, `P-FORK-JOIN` the wait, `P-FORK-LANES` the bands.
So accepting the scope's id there would accept a note about the box as a declaration about one member cancelling another, and it did: measured 2026-09-21, `P-FORK-JOIN` (`lossy`, filed on the scope) was rejected only by its wording.
For that class of loss the rule accepts the terminating end event and nothing else, and says so in the finding.

**There is no longer a `<documentation>` channel, and its removal is a fix.**
A hand-written diagram used to be able to declare the loss on the end event itself.
Measured 2026-09-21, the only text in this corpus that matched was the exporter's own, and it sits on an `endEvent` — `EndBreach_0` in three `modals-*-fork` goldens and in `tenancy-fork`, `EndBreach_1` in `tenancy-fork-beside-party`, `End_3` in `sound/mi-subprocess-fork` — not on a boundary event, as an earlier version of this section claimed.
So the per-element narrowing did not exclude it, and the sentence it matched is a counterfactual: "A plain end and not an error end: an error end event ends every active thread in the process, so it would cancel the instances of the members who did not breach."
Re-mark that end event as an error end and the pre-`fcd7ecb2c` defect passed SOUND, declared by a sentence saying the opposite.
`unsound/refork-counterfactual-documentation.bpmn` is that file, and it is red now.

**A file with no sidecar beside it CANNOT BE JUDGED**, and says so in those words, in an `info` line, at exit 0 — the rule was not run rather than passed.
`--fidelity-report` is opt-in, so otherwise byte-identical XML would be sound or unsound according to how it was emitted — measured: emitting `tenancy-fork-beside-party`'s XML without the flag produced a byte-identical file and exit 1 — and anyone checking a diagram they were handed got a failure about a missing file.

**Nothing in this corpus is exempt by that route any more.**
The two hand-written `sound/` diagrams that really do discard siblings each carry a hand-written sidecar, in the format the exporter renders, so both are checked and both pass ON A DECLARATION.
They were left unevaluated when the rule landed, and the reviewer's objection was the trap that left: adding a sidecar is the obvious thing a later session does, and doing it would have turned the self-test red.
`joined-beside-breach` declares on its split and `mi-subprocess-fork` on its end event, so the pair is also the hand-written witness for both accepted elements.
Their `<documentation>` still says what happens, for a reader in Camunda Modeler; nothing mechanical reads it.
The CANNOT JUDGE path is exercised in `etc/check-bpmn-soundness.selftest.mjs` instead, on a temp-directory copy of a fixture with its sidecar withheld.

#### Green and red, all in the tree

| file | discarded, measured | terminating end | verdict |
| ---- | ------------------- | --------------- | ------- |
| `expected/offering.bpmn` | up to 3 | `End_4 "Breach"` | passes, on `P-NOJOIN` (`lossy`) filed on `Split_1` |
| `expected/tenancy-fork-beside-party.bpmn` | 1 at n=0, 4 at n=2 | `End_3 "Breach"` | passes, on `P-NOJOIN` (`lossy`) filed on `Split_0` |
| `sound/terminate-upstream-of-split.bpmn` | **0** (peak is 2) | `End_6 "Breach"` | passes because nothing is owed |
| `sound/joined-beside-breach.bpmn` | 1 | `End_Breach "Breach"` | passes, on a hand-written note filed on `Split_0` |
| `sound/mi-subprocess-fork.bpmn` | 3 at n=2 | `End_3 "Breach"` | passes, on a hand-written note filed on `End_3` |
| `unsound/historical-fork-undeclared-sibling-loss.bpmn` | 3 at n=2 | `End_3 "Breach"` | **FAILS**, with S1–S4 all PASS |
| `unsound/refork-counterfactual-documentation.bpmn` | 3 at n=2 | `EndBreach_0 "Breach"` | **FAILS**, with S1–S4 all PASS |
| `unsound/refork-beside-party-cross-instance.bpmn` | 4 at n=2 | `EndBreach_1 "Breach"` | **FAILS**, with S1–S4 all PASS, and with a matching `lossy` `P-NOJOIN` in its report |

The three red rows are a set, and each one fails for a reason the others cannot show.
The first is byte-for-byte the tenancy fork as the exporter really emitted it before `fcd7ecb2c`, with the nine-note report it really carried beside it — so it fails the rule while a report EXISTS, which is what makes it a test of the rule rather than of a missing file.
The second is today's fork with the error marking put back: the same defect arriving as a regression rather than as history, and it keeps the exporter's counterfactual `<documentation>` unedited to pin that nothing reads it.
The third is the acceptance test the rule was rewritten around, and the only one where the wording does no work at all: its report carries a `lossy` `P-NOJOIN` that matches the phrase list and is filed on a real junction of the net, and it is refused anyway, because that junction accounts for the `RAND` half of the loss and not for one member of the cast cancelling another.
Measured: disable the phrase list entirely and this fixture stays red.

Measured over the sixteen goldens on 2026-09-21, the other fourteen are silent for one of two reasons, and the split is worth knowing because only one of them is stable.
Eight have a terminating end event that discards nothing: `option`, the three `regcf-*`, `tenancy-barrier`, `modals-may-barrier`, `modals-shant-barrier` and `modals-must-barrier-both-deadlines`.
Six have no terminating end event at all — `consultation`, `handover`, and the four forks, whose breach ends stopped being error ends at `fcd7ecb2c`.
That second group is one commit away from owing a declaration, which is exactly what the last two red fixtures are.
That sentence used to be false, and the correction is the reason this section was rewritten.
Measured 2026-09-21 on scratch copies, putting one `<bpmn:errorEventDefinition>` back on the breach end — one injected line each — and running the rule at its three versions:

| re-marked fixture | rule as first written (`9a7e6be2c`) | after the first repair (`0d79f3b40`) | now |
| ----------------- | ----------------------------------- | ------------------------------------ | --- |
| `modals-may-fork` | exit 0 | exit 1 | exit 1 |
| `modals-must-fork-join-deadline` | exit 0 | exit 1 | exit 1 |
| `modals-shant-fork` | exit 0 | exit 1 | exit 1 |
| `tenancy-fork` | exit 0 | exit 1 | exit 1 |
| `tenancy-fork-beside-party` | exit 0 | **exit 0** | exit 1 |

The last row is why there are three red fixtures and not two: the first repair caught the plain forks and left the one fork that sits inside an unjoined `RAND`, because that file has a `P-NOJOIN` and the others do not.

**Mutation-tested 2026-09-21 against `etc/check-bpmn-soundness.selftest.mjs` (35 fixtures, baseline 0 failures), by breaking one piece of the rule at a time:**

| mutation | failures |
| -------- | -------- |
| every loss reported as declared | 6 |
| no loss ever reported as declared | 6 |
| element test removed (any element accepted) | 3 |
| severity test removed (`advisory` accepted) | 5 |
| junction cover unioned instead of intersected | 2 |
| a cross-instance loss may be declared on the scope | 1 |
| phrase list removed | **0** |

The last two rows are the ones that carry a lesson.
The cross-instance narrowing was invisible to every committed fixture until a self-test leg was written for it, because on the acceptance fixture a note on the scope is refused for a second reason as well — and the three red fixtures survived that mutation on the exporter's wording alone, which is precisely the fragility this rewrite was for.
The phrase list scoring zero is not a gap to fill but the measurement that says it is no longer the rule.

Deleting a sidecar outright leaves exit 0, deliberately, per the CANNOT JUDGE rule above.


S1 and S2 are the properties the deadlocking join violated, and
`unsound/` holds two reconstructions of that shape to prove the check fires on
it. `validate-bpmn.mjs` passes both at zero warnings; this one fails both with a
witness trace naming the flow whose token never arrives.

### The `incoming`/`outgoing` flavor axis

The exporter writes connectivity only as `sourceRef`/`targetRef` on
`<bpmn:sequenceFlow>`, and omits the optional `<bpmn:incoming>` /
`<bpmn:outgoing>` back-references BPMN also allows on a flow node. Both are
legal; the elements are `minOccurs="0"` in the XSD, and `bpmn-js` derives the
connections from the refs, which is why Camunda Modeler renders the fixtures
correctly and why K4 holds.

Not every consumer derives them. **`bpmnlint`, Camunda's own linter, reads the
back-references only**, and without them reports every node in every fixture —
including the sound ones — as disconnected. Measured 2026-07-28 with
`bpmnlint` **11.12.1** and `bpmnlint:recommended` over the **six** files in
`expected/`:

| | without back-refs (the tree as it stands) | with back-refs injected |
| --- | --- | --- |
| `no-disconnected`      | 55  | 0 |
| `no-implicit-end`      | 45  | 0 |
| `no-implicit-start`    | 35  | 0 |
| `label-required`       | 13  | 13 |
| `fake-join`            | 0   | 7 (warnings) |
| `no-gateway-join-fork` | 0   | 1 |
| **total**              | **148** | **21** (14 errors, 7 warnings) |

**No golden in the tree carries back-references** — `grep -c '<bpmn:incoming>'`
returns 0 for all six in `expected/` and for `sound/joined-beside-breach.bpmn`.
So the right-hand column is a *prediction*, measured by injecting the
back-references into scratch copies, not a state this repo has ever shipped.

The residue is not what an earlier version of this paragraph claimed. It said
"65 findings across three good files", dropping to "3, all of them
`label-required` on the unnamed start event" — wrong on the file count (three,
now six), wrong on both totals, and wrong on the character of what survives:
the 13 `label-required` are on start events **and** unnamed sequence flows, and
adding the back-references *introduces* 7 `fake-join` warnings and a
`no-gateway-join-fork` that the disconnected reading had masked. Supplying them
would not be a pure improvement.

So this is a fidelity note about the emitted XML rather than a defect in it.
The emitter change is small if it is ever wanted, but the table above is the
reason to decide it on purpose rather than reflexively: it trades 135 findings
away and 8 findings in.

Recorded here for the same reason the DMN flavor axis is recorded: a construct
one conforming tool accepts and another rejects is a property of the
interchange, not of either tool.

(And a linter is not an engine. With back-references supplied, `bpmnlint`
reports exactly one `label-required` on each of the two deadlocking diagrams in
`unsound/` — and **nothing whatever about the deadlock**, which
`check-bpmn-soundness.mjs` catches with a witness trace and jBPM confirms
independently.)

## Watching it animate: the token-simulation baseline

`etc/bpmn-token-sim/` drives bpmn.io's own `bpmn-js-token-simulation` over
every file in `expected/`, headlessly, and screenshots what a reader would see.
It is the P2a experiment of `specs/todo/lexipedia-superset/LTS-VISUALISER.md`
§7.2, and its findings — case by case, what the animation can and cannot say
about the rule — are in `specs/todo/lexipedia-superset/P2A-TOKEN-SIM-BASELINE.md`.
It has its own `package.json` and touches no lockfile here:

```sh
cd etc/bpmn-token-sim && npm ci && npm run build && npm run run
```

It is not a check and has no verdict. The short version of what it found
(2026-09-15, re-run 2026-09-15 17:19 UTC over all fourteen — 2026-09-16 in
Singapore — and again at 20:25 UTC after `d544ed22`): the simulator accepts every
file without complaint and animates a `MUST`, a `MAY` and a `SHANT` with the
same token and the same buttons; every barrier/fork pair animates identically —
`tenancy-*`, `modals-shant-*`, `modals-must-*` and, since `d544ed22`,
`modals-may-*`; no timer fired on its own in 4.5 s of wall clock (the simulator
has no clock — timers are play buttons); a breach end event does not stop the
siblings; and the `SHANT`'s `completionCondition` is imported but never
consulted — one instance, one click. The 17:19 run had found one pair that
differed: `modals-may-fork`'s lapse timer landed on the chair's `MUST Publish`
where the barrier's landed on Fulfilled. The runtime does what the barrier drew
in both cases — a permission nobody exercised creates no duty
(`ok/every/run-modals.l4` §7, measured 2026-09-16) — so the fork's drawing was
wrong; `d544ed22` fixed the state graph, the golden now reads `Boundary_0 →
End_2`, and the 20:25 run animates the pair identically (measured;
`P2A-TOKEN-SIM-BASELINE.md` §3.7). `Lower.hs`'s `KNOWN WRONG` note is back to
naming one shape, the bare `PARTY … MAY` it was written for.

## Asking an actual engine: the jBPM/KIE second opinion

Both checks above are ours. `etc/check-bpmn-kie.sh` runs somebody else's — jBPM
7.74.1.Final, a genuinely independent implementation that shares no code with
`bpmn-js` — and it **executes** the process rather than reading it.

```sh
etc/check-bpmn-kie.sh jl4/examples/bpmn/expected/*.bpmn
```

It needs `mvn` and a JDK 11+, downloads ~44 MB of pinned jars into a cache
outside the repo on first run, and **exits 3 with a loud banner when that
toolchain is absent** — never a silent pass. Nothing is added to `package.json`
or the lockfile, and the Maven plugin is pinned as well as the dependencies.

"Absent toolchain" and "broken harness" are deliberately **different exit
codes**, because they have different owners and only one of them is ever
tolerable: 3 is absent (and `--allow-skip` turns it into 0), 4 is broken, and
`--allow-skip` does **not** silence a 4. A typo in the pinned pom, a compile
error in `etc/kie/KieBpmnCheck.java`, and a JVM that dies before printing a
verdict all exit 4. The verdict line itself is the sentinel: exit 1 is only
trusted if the checker actually printed a `RESULT:`, because an
`UnsupportedClassVersionError` also exits 1 and would otherwise be reported as a
defect in a diagram.

**It is not the gate, and it is not a replacement for either check above.**
Work items auto-complete, so it explores exactly one interleaving: it can prove
a deadlock exists but can never prove one absent. `check-bpmn-soundness.mjs`
exhausts every reachable marking, which is why that one is the gate. What KIE
adds is corroboration — when a foreign engine independently parks a token at the
same join our token game names, that is evidence our hand-written semantics are
right.

How much exporter output it actually exercises is worth measuring rather than
assuming, and the answer is: **less than before**, because the goldens grew
faster than the engine's reach. Re-measured over the six committed files in
`expected/`:

| golden                   | `exclusiveGateway` | `parallelGateway` | `conditionExpression` | `default` flow | jBPM |
| ------------------------ | ------------------ | ----------------- | --------------------- | -------------- | ---- |
| `consultation.bpmn`      | 0                  | 2                 | 0                     | 0              | runs |
| `handover.bpmn`          | 1                  | 1                 | 0                     | 0              | **rejects** |
| `offering.bpmn`          | 0                  | 1                 | 0                     | 0              | runs |
| `regcf-advertising.bpmn` | 1                  | 0                 | 2                     | 0              | **rejects** |
| `regcf-reporting.bpmn`   | 1                  | 0                 | 3                     | 0              | **rejects** |
| `regcf-resale.bpmn`      | 1                  | 0                 | 2                     | 0              | **rejects** |
| **total**                | **4**              | **4**             | **7**                 | **0**          | 2 of 6 run |

An earlier version of this paragraph said "across the three goldens there is
exactly one `exclusiveGateway` … and zero `conditionExpression`s", which was true
of a directory that has since doubled. There are now four exclusive gateways and
seven guarded flows — the three Reg CF files brought both — and still **zero**
`default` flows anywhere.

The conclusion survives the correction and in fact sharpens: **every** golden
that has a real branch is one jBPM rejects. `handover.bpmn` is rejected for axis
A4, and all three Reg CF files are rejected too — two of them for A4's defect
class (an L4 name inside a `conditionExpression` declared as a formal
expression), and `regcf-reporting.bpmn` because `Decide_0` takes two incoming
edges — the start edge and the renewal loop, since the 2026-08-02 reroute that
put `Decide_0` in front of `Split_0`; before that reroute the same file was
rejected for its mixed gateway. So branching has
still never been executed on exporter output. Most of what the engine confirms,
it confirms on files written by hand for this purpose.

### It agrees, everywhere it can run

All twelve fixtures in this tree, measured together — `bpmn-moddle@10`,
`check-bpmn-soundness.mjs`, and `etc/check-bpmn-kie.sh` (jbpm-bpmn2
7.74.1.Final, JDK 17.0.20). An earlier version of this table listed eight and
concluded "agreement on all six files jBPM can compile", which silently omitted
the three Reg CF goldens whose rejections were disclosed only in
`../legal/regcf/PROJECTIONS.md`. They are rows here now.

| fixture                                              | `validate-bpmn.mjs` | `check-bpmn-soundness.mjs` | jBPM                                  |
| ---------------------------------------------------- | ------------------- | -------------------------- | ------------------------------------- |
| `consultation.bpmn`                                  | OK, 0 warnings      | SOUND                      | COMPLETED                             |
| `offering.bpmn`                                      | OK, 0 warnings      | SOUND                      | ABORTED via error end event `Breach`  |
| `handover.bpmn`                                      | OK, 0 warnings      | SOUND                      | **rejected at compile, see A4**       |
| `regcf-advertising.bpmn`                             | OK, 0 warnings      | SOUND                      | **rejected at compile**, A4's defect class: `` `notice complies with Rule 204(b)` OF notice `` in a `conditionExpression` |
| `regcf-reporting.bpmn`                               | OK, 0 warnings      | SOUND                      | **rejected at compile** (re-measured 2026-09-15): `This type of node [Decide_0, ongoing reporting obligation] cannot have more than one incoming connection!` |
| `regcf-resale.bpmn`                                  | OK, 0 warnings      | SOUND                      | **rejected at compile**, A4's defect class |
| `sound/joined-beside-breach.bpmn`                    | OK, 0 warnings      | SOUND                      | COMPLETED                             |
| `unsound/historical-handover-edge-counted-join.bpmn` | OK, 0 warnings      | UNSOUND (S2)               | **rejected at compile, see A4**       |
| `unsound/deadlock-boundary-in-rand.bpmn`             | OK, 0 warnings      | UNSOUND (S2)               | **DEADLOCK, token parked at `Join`**  |
| `unsound/deadlock-ror-in-rand.bpmn`                  | OK, 0 warnings      | UNSOUND (S2)               | **DEADLOCK, token parked at `Join`**  |
| `unsound/mislabelled-gateway-direction.bpmn`         | OK, 0 warnings      | UNSOUND (**STRUCTURE**; S1–S4 all pass) | **rejected at compile**: >1 incoming on a node it built as a `Split` |
| `unsound/unsafe-xor-join-after-rand.bpmn`            | OK, 0 warnings      | UNSOUND (S4)               | **DUPLICATION, `Fulfilled` fired 2x** |

**jBPM compiles 6 of the 12 and rejects the other 6.** On the six it can run,
its verdict agrees with `check-bpmn-soundness.mjs` in both directions — with the
`unsafe-xor-join` row carrying a caveat, because DUPLICATION is our firing-count
heuristic layered on top of jBPM rather than jBPM's own verdict (which is
COMPLETED). See `unsound/README.md`.

The `mislabelled-gateway-direction` row is **not** agreement, and is marked so
it is not read as such: jBPM rejects that file because it cannot build a node
with multiple incoming and multiple outgoing flows at all, while the checker
plays exactly that shape happily and objects only to the *attribute*. Two
measurements, two questions, one coincident verdict.

**The load-bearing detail: jBPM's _compile_ phase caught none of the join
defects.** Once the missing guard below was supplied it passed every compilable
fixture at zero errors, and only execution found anything. A KIE gate that
merely compiled would have been parse-level agreement — nearly free, and worth
nearly nothing. That is why this harness runs the process. (Compile-time
rejection does catch the *structural* defect in
`mislabelled-gateway-direction.bpmn`, which is the one kind it can see.)

**And the sharpest limit, stated plainly: the one fixture that is _real_ pre-fix
exporter output is one jBPM cannot read.** `historical-handover-edge-counted-join.bpmn`
is what the exporter actually emitted before `addJoin` was fixed, and it
genuinely deadlocks; jBPM rejects it at compile time for axis A4, an unrelated
expression-language problem. The soundness checker caught it. The engine could
not be asked. Two hand-written reconstructions of the *same class* of defect are
what jBPM does confirm.

An earlier version of this table said "full agreement in both directions". That
was overstated in two ways worth keeping on the record: `offering.bpmn` was
producing a spurious DUPLICATION finding whose appearance depended on how many
other files were on the command line (the firing census was keyed on node
**name**, and adaptation A2 clones end events while keeping their names — so two
distinct nodes firing once each were counted as one node firing twice); and the
two tools' agreement on `offering.bpmn` was over different behaviours, since the
soundness checker modelled its error end event as an ordinary sink while jBPM
terminated the instance. Both are fixed; the second is described under
`sound/joined-beside-breach.bpmn`.

### Flavor axes, recorded the way the DMN axis is

Every adaptation the harness applies is printed. **Not every printed line is a
flavor axis**, and an earlier version of this section said otherwise; the
printed labels now say which is which. A0, A1, A2 and A6 are engine-vs-modeller
differences and are **not** defects:

- **A0 `isExecutable="false"` → `true`.** Deliberate in the exporter (see
  `L4/Bpmn/Emit.hs`) so Camunda will not apply executable-process validation to
  a picture. Flipped in memory only; flipping it in the exporter would rewrite
  all six goldens.
- **A1 abstract `<bpmn:task>` → `<bpmn:userTask>`.** jBPM needs an
  implementation binding; Camunda and `bpmn-moddle` accept the abstract form.
- **A2 end event with more than one incoming flow.** Spec-legal implicit merge,
  accepted by Camunda; jBPM's `EndNode`/`FaultNode` both reject it. Splitting it
  into N single-incoming copies is exactly equivalent, since each arriving token
  ends independently. This is the one **structural** rewrite the harness makes,
  and it is why "jBPM checks the emitted file" is not quite true: jBPM checks a
  document this harness produced from it.
- **A6 gateway with no `gatewayDirection`.** BPMN 2.0 makes the attribute
  optional and defaults it to `Unspecified`; Camunda accepts its absence; jBPM
  refuses outright with `Unknown gateway direction: null`. A genuine flavor axis
  that **exporter output never reaches**, since every emitted gateway sets it —
  so in practice this only ever fires on a hand-written file.

  **jBPM implements only two of BPMN's four directions**, and it picks the node
  type from this attribute. Measured on one fixture, three runs, nothing changed
  but the attribute (`unsound/mislabelled-gateway-direction.bpmn`, jbpm-bpmn2
  7.74.1.Final, JDK 17.0.20):

  | declared     | jBPM builds | and says                                                                            |
  | ------------ | ----------- | ----------------------------------------------------------------------------------- |
  | `Diverging`  | a `Split`   | `This type of node [Split_0, one of] cannot have more than one incoming connection!` |
  | `Converging` | a `Join`    | `This type of node [Split_0, one of] cannot have more than one outgoing connection!` |
  | `Mixed`      | nothing     | `Unknown gateway direction: Mixed`                                                   |

  And the fourth value, measured separately by putting the literal string on
  `consultation.bpmn`'s `Split_0` — a gateway jBPM otherwise runs to COMPLETED:

  | declared        | jBPM builds | and says                                 |
  | --------------- | ----------- | ---------------------------------------- |
  | `Unspecified`      | nothing     | `Unknown gateway direction: Unspecified` |
  | (attribute absent) | nothing     | `Unknown gateway direction: Unspecified` |

  The second row was re-measured on 2026-07-28 and **corrected**: it previously
  read `Unknown gateway direction: null`, which no run produces. Omitting the
  attribute is not a third case — the XSD declares `default="Unspecified"`, so
  the parser materialises that value and jBPM then rejects it by name, giving a
  message identical to the row above. (A verification pass reported the opposite
  — that omitting the attribute makes the file compile. It does not; measured on
  `unsound/mislabelled-gateway-direction.bpmn` with every `gatewayDirection`
  attribute stripped, jBPM reports `errors=1` and `RESULT: 1 file(s) with
  findings.`)

  So jBPM accepts **only** `Diverging` and `Converging` — it rejects the XSD's
  own default both by name and by omission, and by omission it is the same
  rejection, not a distinct one. Nothing emitted today is affected:
  `grep -ho 'gatewayDirection="[A-Za-z]*"'` over `expected/`, `sound/` and
  `unsound/` returned 15 `Diverging`, 6 `Converging`, 1 `Mixed` and **no**
  `Unspecified` when this was written (2026-07-28); on 2026-09-15 the same grep
  returns 24 `Diverging`, 7 `Converging`, and **no** `Mixed`. It is a latent
  hazard rather than a live one, recorded so that
  the first gateway with one incoming and one outgoing flow — which
  `gatewayFlowFor` would correctly call `Unspecified` — is a known cost and not
  a surprise.

  The `Mixed` case **was** reached by exporter output between 2026-07-28 and
  2026-08-02: `expected/regcf-reporting.bpmn`'s renewal loop re-entered at
  `Split_0`, which made the gateway genuinely mixed and jBPM would not read it.
  Unlike A0–A2, the harness cannot adapt around that — the shape, not the
  spelling, is what jBPM has no node for. The 2026-08-02 reroute (commit
  `30308c4f`) put `Decide_0` in front of `Split_0` and sent both arrivals
  through it, so the gateway is `Diverging` again and no emitted file says
  `Mixed` today; jBPM now rejects the same file one node earlier, for
  `Decide_0`'s two incoming edges (table above, re-measured 2026-09-15 with
  `etc/check-bpmn-kie.sh`). An earlier version of this paragraph kept saying
  `Mixed` for six weeks after the reroute. Before the original measurement the
  same rejection was attributed to mixedness on the strength of the `Diverging`
  message, which is about incoming arity; the difference is recorded in
  `../legal/regcf/PROJECTIONS.md` §3 and `unsound/README.md`.

A5 is neither, and used to be filed with the gaps below by mistake:

- **A5 timer event definition with no `timeDuration`/`timeCycle`/`timeDate`.**
  Purely defensive. The exporter emits a body on **every** timer event
  definition, so this fires zero times across every fixture in this repository;
  the only file that ever triggered it was a hand-written one that has since been
  given the shape the exporter really emits. A binding the exporter never omits
  is not a gap in the exporter, and not a disagreement between tools either.

The remaining two are **real gaps in the emitted XML**, not tool disagreements:

- **A3 — a diverging `exclusiveGateway` with no guard at all.** **Narrowed, not
  gone.** The claim here used to be that `grep -c conditionExpression` over every
  fixture returns 0. That was true when `handover.bpmn` held the only exclusive
  gateway in the tree; it is now false, because the three Reg CF goldens carry
  **7** `conditionExpression`s between them (see the table above), lowered from
  the corpus's `IF`/`ELSE` chains. What is still true is that **no** fixture sets
  a `default` flow, and that a bare `ROR` ("one of") emits an XOR split with no
  guard at all — so on `handover.bpmn` A3 still fires, and **no** engine can
  decide that branch. This is precisely the **F4 seam**: those guards are what a
  referenced DMN decision would supply. The harness injects a deterministic
  stand-in purely so execution can proceed — **which means the single path jBPM
  explores is chosen by our own adaptation**, not by the file: every multi-way
  exclusive gateway takes its first outgoing flow in document order. Do not read
  the explored interleaving as representative. (Where a guard *is* emitted, it
  runs into A4 instead: the text is L4, not DRL.)
- **A4 — L4 source text labelled as a formal expression.** The original witness
  is `handover.bpmn`'s conditional boundary event, whose body is
  `<bpmn:condition xsi:type="bpmn:tFormalExpression">` `` `grace period` ``
  `</bpmn:condition>` — a backticked L4 name, with no `language` attribute and no
  `expressionLanguage` on `<definitions>`. So the file asserts this is a formal
  expression in the default language while it is in fact an identifier. Camunda
  Modeler renders it happily; Drools takes the claim at face value, tries to
  parse it as DRL, and rejects the whole file with an ANTLR error.

  **The same defect now appears in a second place**, and the earlier "this is the
  one fixture no engine can run" no longer holds: the `conditionExpression`s on
  the Reg CF gateways are L4 too, so `regcf-advertising.bpmn` and
  `regcf-resale.bpmn` are rejected the same way (`Unable to Analyse Expression`
  `` `notice complies with Rule 204(b)` OF notice ``). Counting from the table
  above, jBPM rejects 6 of the 12 fixtures: four for this, one for
  `regcf-reporting.bpmn`'s two-incoming `Decide_0` (A6's mixed gateway, before
  the 2026-08-02 reroute), one for the deliberate structural fixture. It is a fidelity defect
  rather than a flavor axis: the honest emission would set `language` to
  something naming L4, or drop the `tFormalExpression` type.

Also seen and deliberately ignored: non-fatal XSD chatter on stderr about
`bpmn:tFormalExpression` for `timeDuration`, which does not stop compilation.

## How the defects in here were actually found

Worth recording, because the two methods are different and neither would have
found the other's.

Six defects came from an **adversarial review**: running the exporter on inputs
nobody had tried — an interrupting boundary inside a `RAND` branch, a `PROVIDED`
guard on a joined branch — and doing arithmetic on the emitted coordinates
rather than looking at the picture. That is how the inverted prohibition, the
deadlocking join, the dropped `WITHIN` windows and the crossing geometry
surfaced.

Three more came from **reading the fixes' own diff and asking what each did not
cover**: `raceArms` settled where a prohibition's arms go but not what the
boundary is *called*; the lapse timers of one fix silently invalidated a
fixture's stated purpose in another; and the channel offsets stopped separating
flows past the point where they fit in the gutter. None of the three is
reachable from the inputs the review tried.

The common thread, and the reason both methods were needed: **every defect
produced plausible, well-formed, green output.** None of them looked like a bug
from anywhere except a test that asked what the diagram *means*.

One note was also **removed** rather than fixed. `P-JOIN-FOLDED` said a join had
been folded into an enclosing gateway and nothing was lost. It made sense under
the edge-counting join it was written for, and cannot fire under the token proof
that replaced it: folding needs an enclosing junction to have drawn its join
while sharing this one's join target, and sharing the target is exactly what
gives the enclosing branch two arrivals and makes its own proof fail first. See
`addJoin` in `Lower.hs` for the argument in full. A failed proof now has one
outcome, `P-NOJOIN` at `Lossy`, which is safe whether or not anything was really
lost.

## Regenerating

Delete the golden and re-run the suite twice (the first run writes it and fails
by design, the second confirms it is stable):

```sh
rm jl4/examples/bpmn/expected/offering.bpmn
cabal test jl4:jl4-test --test-options='--match "bpmn export"'
```
