# Presumption and assertion: the contract for evaluators and exporters

Status, checked 2026-12-29 against `unstable` 3e958e4345: two small parts are built: the mark `@nonassertable` on a definition (§6), which is read, kept and printed and on which nothing acts yet, and the choice between a soft and a hard reading of an input that was left out, as `--presumption` of `l4 batch` and `presumption` of a service request (§1 only names it; `../TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.1 describes it).
Not built: a request that asserts a named step, the `asserted` list in the answer (§4), and a presumption on a named step (§7).
`main` has none of it.

**Status:** proposed, 2026-10-09, revised the same day after four rounds of Opus adversarial review (§14 says what each changed); nothing in this document is built (older; see the line above).
It is the normative statement of a design whose measurements are in `../PRESUMPTION-SCENARIOS.md` and whose founding ruling is §7 there (Meng, 2026-10-09, in chat): named derived nodes may be asserted by a request, default-open, opted out by `@nonassertable`, with an `asserted` list in the answer.
That ruling is recorded in `UNKNOWN-EVALUATION-SPEC.md` §5 (2026-10-09, the revision that carries this document), so by repo `CLAUDE.md` §4 it is decided; what it decides, and what it leaves assumed or proposed, is stated there.
The bench "Presumption and Assertion" (`claude.ai/artifact/M9L8KvYihHAoUgwHrqWevm`) has since ruled cards C1 to C6b, 2026-10-10 to 2026-10-12, and each is recorded where its question is owned: C1 in §5.4, C2 in §7, C3 in §13, C4 in §4.1, C5 in §8, C6 and C6b in §3.
Every other choice here is **assumed, not ruled**, is marked so, and is made so that it can be reverted alone.
Where a sentence describes what the tree does today it says _today_ and cites a line at `c6d081622`.

**Who this is for.** Anyone implementing an evaluator that answers requests (jl4-core, jl4-service, `l4 batch`, jl4-mlir, the ladder) or an exporter that projects L4 into another system.
The ladder diagram is the reference **model** for what an assertion and a presumption are: §2 maps every concept here onto the ladder's own, and says which parts of the ladder are semantics and which are only drawing.
The ladder is not the authority on **values**: U10b (`UNKNOWN-EVALUATION-SPEC.md:1294`) holds the ladder's `nodeValue` to the Haskell evaluator and lists where they diverge, and this document keeps that.

**Owning documents this touches.** `TYPICALLY-ONE-BEHAVIOUR-SPEC.md` (T1, T3, T4, T6, TU-wire-b), `IMPLICIT-PROPS-DESIGN.md` §11.5 (R8), `SURFACE-SUGAR-CLUSTER-2026-09.md` (D7.3), `UNKNOWN-EVALUATION-SPEC.md` (§5, U8, U9, U10), `UNKNOWNS-BACKEND-CONTRACT.md` (a description of the tree), `RUNTIME-INPUT-STATE-SPEC.md`, `ladder-diagrams-2026/DESIGN.md` (§19, §22, §26, §27), `WHERE-INLINING-SPEC.md` (§7, §10).
§12 lists which of their sentences this document supersedes.

---

## 1. Vocabulary

- **Input.** A fact the exported rule is `GIVEN`, a section `GIVEN` it reads, or a field of a record among those.
- **Named step**, or **node.** A definition with a name that the exported rule relies on: a `WHERE` local, or a definition at section or module level.
  In the ladder a node is a box (a leaf) or a group (a fold); a nullary `WHERE` local is drawn as a leaf (`jl4-lsp/src/LSP/L4/Viz/Ladder.hs:431–437`, `:507–522`, `:665–687`), and its definition is reached by the expand gesture (`WHERE-INLINING-SPEC.md` §7).
  Under §3 as ruled (C6b), an application of a definition with a `GIVEN`, keyed as an atom of the exported rule's unfolding, is a node too.
- **The root.** The exported rule's own result.
- **Source** of a value, one of four:
  - **supplied**: the request gave the input a value;
  - **asserted**: the request gave a named step a value (§4); supplying an input is the leaf case of asserting, and this document uses _asserted_ for named steps only;
  - **derived**: worked out from the node's definition;
  - **presumed**: taken from a `TYPICALLY` because nothing supplied or asserted it (R8, T1).
- **Forced.** A value is forced when the evaluation reads it.
  Reporting is by forcing (T6, today: `notePresumedForce`, `Machine.hs:472–483`, called from `evalRef`, `:6010–6014`): a presumption or assertion the evaluation never read is not listed.
  Known gap, today's and inherited: a reader that peeks at a thunk without `evalRef` (`peekWHNF`, `peekNF`, `peekName`) sees a filled value without reporting it (`Machine.hs`, the comment on `presumable`); the peeks of the deontic machinery feed only the deontic log and the wording of a note, and the answer forces an event's party and action through `evalRef` (`TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.1), and an asserted value bound as a value has the same gap.
- **Soft / hard.** The presumption switch (T4, TU-presume; today: `--presumption`, `"presumption"`).
  Hard withholds presumptions; it never withholds supplied values or assertions.
- **Absent / `null`.** T3's two absences on the wire, today: a key left out is a gap; `null` is "not known", a value on a `MAYBE` and a refusal elsewhere.
  This document does not change T3.

## 2. The ladder as reference model

The ladder core already models every concept above, positionally.
Implementers copy the first table and not the second.

**Semantics (copy these).**

| concept                   | ladder                                                                                                                           | where                                                                                 |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------- |
| a node                    | `NodeId`, a box or a group                                                                                                       | `types.ts:236–241`                                                                    |
| supplied / asserted       | an entry in `ViewSpec.valuation`; on a group it is an **override**: the group takes the value and its children are not consulted | DESIGN §19 (`:778`); `types.ts:236–241`; `nodeValue`, `layout.ts:244–249`             |
| presumed                  | an entry in `ViewSpec.defaults`, laid _under_ `valuation`; `valuation` wins where both have an entry                             | DESIGN §26.3 (`:1665`); `types.ts:247–262`; `effectiveValuation`, `layout.ts:326–331` |
| derived                   | a group with no entry of its own derives from its operative children, three-valued                                               | DESIGN §6, §19                                                                        |
| soft / hard, as a display | `ViewSpec.respectDefaults`: true lays the defaults under, false withdraws them                                                   | DESIGN §26.3; `layout.ts:313–327`, `:434–439`                                         |
| provenance                | `ViewSpec.provenance` marks a **declaration site** ("this leaf has a TYPICALLY clause"), not the source of the current value     | DESIGN §26.3 (`:1665–1670`); `types.ts:266–267`                                       |
| the root                  | the diagram's output, which carries no entry of its own (this document's reading; DESIGN §19 does not say it)                    | —                                                                                     |

Two places where the ladder and the evaluator differ, stated so that nobody copies the wrong one:

- **What an answer rests on** is defined by **forcing in the evaluator** (§5.2), not by the ladder's `energize`, which still energizes an overridden group's children for their own entries and every branch of an OR (`layout.ts:475–476`, `:515`) and so over-counts.
- **A withheld presumption is an unknown, not a refusal, and on the connectives the two agree once the lift lands.** T4 rules an absent input with a withheld default "absent with none (stuck in decide mode, unknown in explore mode)" (TYPICALLY spec `:331`); `UNKNOWN-EVALUATION-SPEC.md` §4.8's `Presumed v` provenance for it is design, not built.
  Under U1 a term `AND FALSE` is FALSE whatever the order (UES `:369`, row 1 at `:688`), as in the ladder (`layout.ts:244–246`); order matters only for errors and ⊥ (U1b), and U10b lists the remaining divergences and holds the ladder to the evaluator (`:1260`).
  At `c6d081622` the lift is not built: `q AND FALSE` is stuck on `q` (`Machine.hs:7310`, `stuckOnAssumed`; the installed binary says "needed to know the value of q"); #556, merged 2026-10-09, builds it.

**Drawing (do not copy these into an evaluator).**

| rule                                                                                | why it is UI only                                                                                                                      | where                               |
| ----------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------- |
| an override on a call panel holds only while the panel is folded (`dropOpenPanels`) | it keeps an open drawing honest; an evaluator has no open or folded state                                                              | DESIGN §27.1; `layout.ts:1230–1248` |
| one click sets the value on every box with the same `atomId` (`spreadValue`)        | a gesture; the wire names a node once                                                                                                  | DESIGN §27.1; `viz-adapter.ts`      |
| click cycles U → T → F → U                                                          | a gesture                                                                                                                              | DESIGN §19                          |
| `types.ts:38`: "a group's value derives; it is never presumed"                      | true today; §7, ruled 2026-10-11 (C2), gives `defaults` group entries when built, and this row and the line are amended in that change | `types.ts:38`                       |

**What the ladder gains (assumed).** A `ViewSpec.asserted: ReadonlySet<NodeId>` beside `provenance`, so an asserted node, leaf or group, can be drawn as told rather than worked out; it is not a provenance, because provenance marks declaration sites (`types.ts:266–267`).

One consequence of taking the ladder as the model: **an assertion on a group subsumes conflicting children** (DESIGN §19's "override, without a witness").
The contradiction-detecting alternative is deferred there and deferred here (§13).

## 3. Which named steps may be asserted, in this version

**DECLINED 2026-10-11.** Meng marked `decline` on bench card C6 (Presumption and Assertion, `claude.ai/artifact/M9L8KvYihHAoUgwHrqWevm`, collection `l4-presumption-assertion-1010`) at 13:46:12Z, with the note "Feels like we should just bite the bullet and force prereqs to resolve because accepting this is tantamount to not shipping ?!"; read from the store by 2026-10-12. The card had recommended accepting, as the first version's scope, the narrowing this section carried from 2026-10-09 (a definition with no `GIVEN` of its own, in the main module, whose name is unique among the main module's nullary definitions and its inputs), with the C1 term key from R3 as the named next step for parameterised definitions; declined, that narrowing is not this version's scope, and C6b, next, says what is.

**RULED 2026-10-12.** Bench card C6b (Presumption and Assertion, `claude.ai/artifact/M9L8KvYihHAoUgwHrqWevm`, collection `l4-presumption-assertion-1010`) carries Meng's `modify` mark for option D, made on the page at 02:21:42Z, with the note, verbatim: "• keep D's labels as the identity; • make the refusal name the canonical label ("did you mean `is adult` OF (c's claimant)?"); • bring option C into v1 as the alias channel, rather than leaving it for v1.1; • add the #1033 normaliser as a condition." It replaced a mark Claude had written into the store 26 seconds earlier from his ruling in chat, which carried the same four changes; his words in chat that morning say why "into v1": "we are going to try to get that functionality into this round of work because i don't know how far away a v1.1 coding effort might be." The ruling is D as the card printed it, changed by that note where the two differ. D: the address of an application is the label of its R3 atom, with the binders it reads round it, pinned at its written sites; two copies of one term are one address and pinning it pins both; one definition applied to two arguments is two addresses; the bare name is accepted where the rule's unfolding has one atom with that callee and refused naming the atoms otherwise; the ladder's `atomId` is accepted as an alias and published as `id`, equal to the drawn box's where there is one. Its printed conditions: (1) an assertion pins every copy of the atom in every activation, an atom under a list function or quantifier on every element, flagged `repeated` from the path; (2) the pin is the request binder's: the asserted value is a root fill (`REQUEST-BINDER-SPEC.md` §3.3, `FromAssertion`) and §3.4's traversal, applied to sites as well as bodies, points every written site of the atom at it; an atom with a copy at a written site that unfolds to several atoms, or inside a helper the rule also passes as a function value, is refused naming the helper, and the per-rule specialisation that lifts those refusals is v1.1; (3) sites inside recursive definitions are refused, not unfolded, and nodes inside imported modules stay out while applications of imported definitions are in; (4) nullary locals keep §3.1's name addressing and module-wide census unchanged, so C5 stands; (5) C4's entry keeps `name` (holding the label) and gains `id`, `repeated` and `drawn`; CSV headers are RFC 4180 quoted; MCP carries `assertions` as an object with free-form keys so labels are not sanitized; (6) exporters lower no application as assertable in this version and say so; (7) the reference page names smucclaw/l4-ide#1033 item 3 (`p's adult` and `adult OF p` are two atoms until `AtomKey` normalises them); (8) this document's §3, §3.1, §4.1, §4.2, §4.3, §5.3 and §13 change as the card's design note (BULLETTIME v4, 2026-10-12, not in this repository; the card's evidence prints its figures) states in its §9 and §10, the "positional `atomId`" sentence leaves §13 in both live copies of this document (on `unstable` and on this branch), and `WHERE-INLINING-SPEC.md` §10.1 gains a note that the schema keys nested applications by R3's rule one level down, marked `drawn: false`. By the note's third bullet, option C, which the design note put in v1.1, is in this version; by its fourth, condition (7)'s documented hazard becomes work in this version, and the two spellings are one atom. The question the card put inside the ruling, whether to exclude the 572 nullary record constants, is answered by its printed recommendation, which the note leaves unchanged: every atom is listed with its `type`, BOOLEAN and enum first and nodes that read no input last, and none is excluded (§4.3). This revision makes condition (8)'s edits to this copy only; the `unstable` copy and `WHERE-INLINING-SPEC.md` are not edited by it. Nothing in the ruling is built.

_Note, 2026-12-02 (carry of #611):_ this copy is now the `unstable` copy; the `WHERE-INLINING-SPEC.md` §10.1 note of condition (8) is still not made. Condition (7)'s normaliser is built (legalese/l4-ide#636, merged 2026-10-13; `L4.Viz.AtomKey.fieldReads`); nothing else in the ruling is.

A request may assert any named derived node of the exported rule's **unfolding**: the rule's body with every main-module helper it applies unfolded in place, each helper's parameters replaced by what the rule applied them to and its `WHERE` locals put in (the substitution the ladder's `expandCall` makes; R3, `WHERE-INLINING-SPEC.md` §10.1).
Those nodes are:

- a definition **with no `GIVEN` of its own**, module- or section-level or a `WHERE` or `LET … IN` local at any depth (both are allocated the same way, `Machine.hs:1582–1589`), defined in the main module, addressed by its **name** (§3.1);
- an **application** of a definition with a `GIVEN`, the callee defined in the main module or in an `IMPORT`, addressed by the **label** of its atom (§3.1): the application as it reads in the rule's own context after unfolding; one that reads a variable bound on the way by a `CONSIDER` pattern or a lambda carries those binders round it, so that two copies of one term are one node, one definition applied to two arguments is two, a site under a binder it reads is one node per binding, and a site under a binder it does not read is the same node as its copies elsewhere.

What stays out: a node inside an imported module (the reason given is that imported modules are evaluated once at deploy into a shared environment, `jl4-service/src/Compiler.hs:143`, `:321`, `Backend/Jl4.hs:1303`; half of that reason stopped holding on 2026-11-26, see the paragraph below; and the unfolding does not enter them); a site inside a recursive definition, which the unfolding does not enter (refused, "inside `f`, which is recursive"); a site inside a helper that the rule also passes as a function value, which the unfolding does not enter either (refused naming the helper); the root; a `@nonassertable` definition and every application of it.

**Why the exclusion of a node inside an imported module stays (half of its reason stopped holding 2026-11-26; this paragraph written 2026-11-27, read at `53207b66b`, not run).**
The reason had two halves: that imported modules are evaluated once at deploy, and that the environment is therefore shared by every request.
The first half is still so on the direct path: the imports' heap is allocated once, at deploy, and as far as a grep shows no host in the tree forces it (outside `EvaluateLazy.hs`, only tests call `evalExprForLedgerWithEnv` or `moduleEnvForLedger`; the code's own comment, `EvaluateLazy.hs:1519–1523`, allows that a host could); on the wrapper path each request runs in a session of its own (`jl4-service/README.md:550`).
The second half no longer holds, on either path: each `#EVAL`, `#TRACE` and service request reads an imported rule over a copy of its own, for rules whose free names are all in the environment given (`EvaluateLazy.hs:1532–1536`).
The copy is made here: `evalModuleAndDirectivesWith` (defined at `jl4-core/src/L4/EvaluateLazy.hs:1418`) calls `forEachDirectiveFreshHeap` (called at `:1435`, defined at `:1472`), which calls `freshImportsHeap` (called at `:1484`, defined at `:1541`), once per directive.
The service's direct path reaches that from `jl4-service/src/Backend/Jl4.hs:1297`, through `execEvalExprInContextOfModuleWith` (defined at `:1643`) and `execEvalModuleWithDefaults` (called at `:1652`, defined at `:1128`, which calls `evalModuleAndDirectivesWith` at `:1141`).
The wrapper path reaches it from `Backend/Jl4.hs:2205` (`GetLazyEvaluationDependencies`, `jl4-lsp/src/LSP/L4/Rules.hs:1912`), through `Rules.hs:1455` and `execEvalModuleWithEnvAndImports` (`EvaluateLazy.hs:1116–1118`), which calls the same `execEvalModuleWithDefaults`.
Meng ruled the behaviour on 2026-11-26 (CLEANSLATE; smucclaw/l4-ide#1116, `legalese/l4-ide#886`): every `#EVAL`, `#TRACE` and service request reads an imported rule afresh, with no opt-out for the service; the ruling is recorded at `EvaluateLazy.hs:1538–1540` and `jl4-service/README.md:552`.
The restriction itself stays, **assumed, not ruled**, because applying an assertion to each request's copy of the imports' heap is not designed here.
§13 keeps asserting an imported definition as a non-goal.
The three cites in the bullet are `c6d081622`'s and were not corrected in place: at `53207b66b` `Compiler.hs:68` is a blank line, `Backend/Jl4.hs:1070` is a line of `evaluateWithCompiledDeontic`'s signature, and `:332` is the `sharedModule` field of a record that also holds the environment; the lines that now hold what they pointed at are `Compiler.hs:143` (the `typecheckAndEvalBundle` call), `Compiler.hs:321` (`importEnv`) and `Backend/Jl4.hs:1303` (`compiled.compiledImportEnv`).
§9's own cites, and the second reason it gives for the main module's URI (the config matches definitions by `moduleUri`), were not re-checked for this update.
Updated 2026-12-02 by the carry of #611: the three cites in "What stays out" above are now the corrected lines named in this paragraph (each re-read on unstable at `ff8a24b01`), and "the bullet" in this paragraph is that parenthesis. Read against this document, two sentences above no longer hold as written: the exclusion is not assumed but ruled, as C6b's printed condition (3) of 2026-10-12, and only for a node inside an imported module; an application of an imported definition is in (§13). The reason that condition rested on is the half that stopped holding on 2026-11-26; whether the ruling stands on the other half is Meng's. The `moduleUri` reason mentioned in this paragraph belonged to §9's earlier seam, which §9 no longer has. The rest of this paragraph is as written on 2026-11-27.

**What an assertion pins.**
Every copy of the node, in every activation: a nullary definition on every application and activation, and an application's atom on every written site that unfolds to it, a site under a list function or quantifier on every element (the schema flags it `repeated`).
Nothing under a pinned node is forced.
The pin is the request binder's: the asserted value is a root fill (`REQUEST-BINDER-SPEC.md` §3.3, origin `FromAssertion`), and §3.4's traversal there, applied to sites as well as bodies, replaces every written site of the atom, in the rule and in every main-module helper, by a reference to that fill.
An atom with a copy at a written site that unfolds to more than one atom is refused naming the helper; a later version specialises the rule per atom to lift that refusal (§13).
An effectful application (R3a (4), `WHERE-INLINING-SPEC.md` §10.1) is keyed per occurrence and is not unfolded.

**What "no `GIVEN` of its own" does not exclude, and what it means.**
Discharge gives a definition that reads section inputs those inputs as trailing parameters (`Discharge.hs:272–279`), and a `WITH` may apply it with other values in the same evaluation; a `WHERE` local is allocated afresh on every activation of its rule (`Machine.hs:1582–1585`), so a recursive rule has many.
In both cases **an assertion pins every application and every activation** to the asserted value, because the assertion is applied where the definition is allocated (§9), and the document says so rather than pretending the definition is evaluated once.

**R3 and this section.**
R3 is ruled for the boxes the ladder draws; an application nested inside a leaf (under a `CONSIDER` pattern or a lambda) has no box, and this section keys it by R3's rule applied one level down: bare where it reads no bound variable, and with the binders it reads put round it, in a hole no term equals, where it does.
The schema marks such a node `drawn: false` (§4.3).

### 3.1 Addressing

An **address** is one of:

- the **name** of a nullary definition, as written, backticks removed, unique among the nullary definitions, the labels and the inputs of the main module (the census below);
- the **label** of an application's atom: the unfolded application with the helper's locals put in, its read binders round it, printed by `prettyLayout` after `restoreMixfixPatterns` (`` `commits theft` OF (f's theft) ``; ``CONSIDER t's `first role` WHEN JUST x THEN `the asserted step` OF (`supplement for` OF x)``), whitespace normalised;
- the **bare name** of a parameterised definition, as shorthand, accepted only when the rule's unfolding has exactly one atom with that callee; otherwise refused naming each atom's label;
- the **id**, the atom's C1 term key hashed as the ladder hashes it (`atomIdOfKey <rule> key`, R3), published in the schema; for a drawn box it is the box's `atomId`;
- **any other spelling of the proposition**: a key that is none of the above is parsed as an L4 expression in the exported rule's scope, checked, and matched on its term key, so that every spelling of one proposition (with `OF` or without, a field opening, `c's`) reaches the same atom (C6b's third bullet).

The label stays the identity (C6b's first bullet): the schema publishes it, `asserted` echoes it (§4.2), and every other address is an alias that resolves to it.
Which reading of a key is tried first, where a key could be read more than one way, is **assumed, not ruled**: a published name, label or id, and only then the parse.

A name in `assertions` is the definition's name as written, backticks removed, and it is matched against every nullary definition of the main module, wherever that definition sits: a helper's local, or one nested in an arm, is not in scope at the exported rule's body (a `Where`'s names are visible only in its own body, `Machine.hs:1582–1585`; the rule's own `WHERE` wraps that body, `Parser.hs:1635`, `:1643`), so scope is not the addressing rule, the name is.
Two nullary definitions with the same name anywhere in the main module (two arms of one rule, or two helpers each with a local `bonus`, the case `Relational/Lower.hs:1309` names) make the name ambiguous, and an assertion of it is refused naming both sites.
An **input** counts in that census too: a section `GIVEN` becomes a nullary definition of its own name at evaluation (discharge keeps the name, `Discharge.hs:300–303`; the direct path's `ReplaceAssume`, `Jl4.hs:1042`; batch's generated binding, `Batch.hs:909`), and a `WHERE` local may legally share its name (the review's probe checks and runs), so a name that is both a local and an input is ambiguous and refused, or an assertion would pin the input with no error.
A label counts in that census too, so a nullary definition named like an atom's label is refused.

A label is matched by exact text after whitespace normalisation.
Two atoms with one label are refused by label and listed with their ids; the C6b design note measured 18 such labels of 10,337 over the commons encodings with an `@export`, and none of 1,709 in canon and legal (2026-10-12; bench card C6b prints the figures).
The term key normalises a field's selector applied with `OF` to a field read before keying (smucclaw/l4-ide#1033 item 3), so `claimant OF c` and `c's claimant` are one atom (C6b's fourth bullet, a condition of the ruling); this is not built, and today `termKey` keys the term as written: nothing in `L4/Viz/AtomKey.hs` rewrites a projection (`Proj`) or a selector's application. (Written 2026-10-11 and built after: legalese/l4-ide#636 merged on 2026-10-13 and smucclaw/l4-ide#1033 was closed the same day; `L4.Viz.AtomKey.fieldReads` now keys `adult p` as `p's adult`.)
A refused key is answered with the canonical label it most likely meant ("did you mean `is adult` OF (c's claimant)?"; C6b's second bullet), as `unrecognisedMessage` does for inputs today (`Presumption.hs`).

## 4. The wire

### 4.1 Request

**Ruled (C4, below), except the decoding and the independence from `presumption`, which are assumed, not ruled.** Beside `arguments`, a request may carry `assertions`, an object from an address (§3.1) to a value:

```json
{
  "arguments": { "married": false },
  "assertions": { "unmarried": true },
  "presumption": "soft"
}
```

An application is asserted by its label (§3.1), here on the rule `offence under s 380` of commons `subjects/sg/penal-code-1871/encodings/legalese/theft-378-379.l4` (lines 280–292 at `27802e28`), the C6b design note's worked example:

```json
{
  "arguments": {
    "f": {
      "building": true,
      "tent": false,
      "vessel": false,
      "as a human dwelling": true,
      "for the custody of property": false
    }
  },
  "assertions": { "`commits theft` OF (f's theft)": true }
}
```

The bare key `commits theft` is accepted there as shorthand, because that rule's unfolding has one atom with that callee, and `f.theft` may then be left out (§5.4).

- A value is decoded exactly as an input of the node's result type is decoded today (`fillDecision`, `Presumption.hs:65–75`): on a `MAYBE`-typed node `null` asserts `NOTHING`, and `JUST NOTHING` cannot be written (PRESUMPTION-SCENARIOS §2.6); on any other type `null` is refused as "not known".
  A node whose type the author did not write is assertable at the type the checker inferred; a node whose type has no JSON decoding is not assertable, and the schema (§4.3) leaves it out.
- A key that is `@nonassertable` (or applies one), is the root, is a node inside an imported module, inside a recursive definition or inside a helper the rule passes as a value, or is ambiguous (§3.1) is refused before evaluation, naming the node and the reason (§5.3).
- A key that reaches no node is refused with the canonical label it most likely meant (§3.1).
- `assertions` is independent of `presumption`: hard mode leaves assertions alone.

**Spellings per surface, and the collision each reserves.** L4 accepts any text as a name, `@assertions` and `@assert:x` included (the review's probe checked and ran both), so no spelling avoids a collision with a possible input; each surface reserves its spelling and refuses the collision loudly.

| surface                                                                                                                                                                                                                                                                                                                                    | spelling                                                                                                                                                                                                                                                              | reserved against                                              |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- |
| service `/evaluation`                                                                                                                                                                                                                                                                                                                      | `assertions` beside `arguments`                                                                                                                                                                                                                                       | nothing: the request is structured                            |
| service `/batch`                                                                                                                                                                                                                                                                                                                           | `@assertions` on a case, beside its flat inputs, as `@id` is (`Types.hs:497–498` reserves `@id` only today)                                                                                                                                                           | an input named `@assertions`                                  |
| MCP tools (flat top-level arguments for a decision function, `McpServer.hs:301`, `:506–510`, with no `presumption`, `:571`; a `DEONTIC` tool nests its inputs under `arguments` with a hand-built schema, `:283–299`; property names are sanitized to `^[a-zA-Z0-9_-]{1,64}$`, `Shared.hs:156–164`, so `@assertions` cannot be advertised) | `assertions`, declared as an object argument with free-form keys, so that a label is never a declared property name and is never sanitized (`Shared.hs:191`, by reading), beside `arguments` on a `DEONTIC` tool; the flat path's excluded-key list (`:510`) gains it | an input named `assertions`, or any name that sanitizes to it |
| `l4 batch` JSON or YAML rows                                                                                                                                                                                                                                                                                                               | `@assertions`                                                                                                                                                                                                                                                         | the same                                                      |
| `l4 batch` CSV                                                                                                                                                                                                                                                                                                                             | a column `@assert:<address>`, its header RFC 4180 double-quoted where the label needs it (cassava, `Batch.hs:52`)                                                                                                                                                     | an input named `@assert:<address>`                            |

A module whose exported rule has an input named like a reserved spelling cannot be served on that surface; `--validate-only`, the deploy-time schema check and the MCP tool listing refuse it, naming the input.

**RULED 2026-10-11.** Meng marked `accept` on bench card C4 (Presumption and Assertion, `claude.ai/artifact/M9L8KvYihHAoUgwHrqWevm`, collection `l4-presumption-assertion-1010`) at 13:39:18Z, option A, with no note; read from the store by 2026-10-12. The ruling, as the card printed it: one spelling per surface, following each surface's own convention, as the table above has them, with `asserted` and `@asserted` in the answer (§4.2) and `assertable` in the schema (§4.3); a module whose exported rule has an input named like a reserved spelling is refused on that surface by name. The card's correction, printed on it: the `@` prefix avoids no collision, since L4 names may contain it, and MCP cannot advertise it; the per-surface refusal is the safeguard, and MCP's spelling follows its sanitizer. None of those refusals exists today. The card's cost said §4's line numbers would be corrected when this was recorded: they are right at this document's base, `c6d081622`, and at this branch's base, `f3e8de0ae`, the same code is at `Types.hs:507–508` (`@id`), `:560–571` (`OutputCase`), `Api.hs:229`, `OpenApiDoc.hs:453` and `Inspector.hs:430–439`.

### 4.2 Answer

Beside `presumed`, every answer that carries a result carries `asserted` (ruled, C4, §4.1): the addresses of the nodes whose asserted value the evaluation forced, each once, in forcing order, an application's as its label (§3.1); a bare name, an id or a parsed expression sent as a key is echoed as the label it resolved to.

```json
{
  "tag": "SimpleResponse",
  "contents": {
    "result": { "value": true },
    "presumed": [],
    "asserted": ["unmarried"]
  }
}
```

- An assertion the evaluation never read is not listed (T6's rule, applied to assertions).
- A refusal the rule reached (`EvaluatorRefused`) carries `asserted` as it carries `presumed` today (`Api.hs:332–337`).
- Any other error carries neither.
- The `/batch` endpoint puts `@asserted` beside `@presumed` on every case, errored ones included, where it is empty (`Types.hs:550–560`; `DataPlane.hs:365–368`).
- `l4 batch` envelopes carry `asserted` beside `presumed` in every case (`Batch.hs`).
- The evaluation result carries the asserted events as a list beside the presumed ones: today `EvalDirectiveResult` has `presumed :: [Presumed]` as a sibling of `trace` (`EvaluateLazy.hs:423`, `:438`), filled at every trace level and rendered by no printer (`:439–443`; TYPICALLY spec `:140`); `asserted` is a second such list.
  Neither is an `EvalTrace` event, and rendering either is a separate item (§13).

### 4.3 Schema

The published schema of a function lists its assertable nodes under a new key beside the inputs, `assertable` (ruled, C4, §4.1), an array of `{name, type, id, repeated, drawn}` (C6b, §3): `name` holds the address, the label for an application and the bare name for a nullary node; `id` is the atom's id, equal to the drawn box's `atomId` where there is one; `drawn` is false for an atom nested inside a ladder leaf; `repeated` marks an atom under a list function or quantifier.
The list is the exported rule's unfolding, one entry per atom, BOOLEAN and enum entries first and nodes that read no input last; nothing is excluded by type, so the nullary record constants (572 of 5,504 reachable definitions over the commons encodings with an `@export`, by the C6b design note) are listed, last, as card C6b recommended and its mark left unchanged.
Left out: nonassertable nodes and applications of them, the root, nodes inside an imported module, sites the unfolding does not enter (inside a recursive definition or a helper passed as a value), ambiguous names, and nodes without a JSON-decodable type.
There is no single schema builder today: the service and MCP build `Parameters` in `Compiler.hs:508–510` (`parametersFromExport`), the CLI builds a JSON Schema through `L4.JsonSchema.generateJsonSchema` (`jl4/app/Schema.hs:23`, `:85`), `L4.FunctionSchema`'s builder is used only by the query plan (`DecisionQueryPlan.hs:264`), the LSP inspector builds a fourth `Parameters` for the deploy sidebar's breaking-change diff (`jl4-lsp/src/LSP/L4/Inspector.hs:419–428`), and jl4-mlir builds a fifth that promises the service's format (`jl4-mlir/src/L4/MLIR/Schema.hs:10–14`, `:1880–1890`).
The key is added at the first four, from one shared helper that lists a module's assertable nodes (**assumed**); jl4-mlir leaves it out while it refuses assertions (§8), and its README says so.
The CLI's schema is goldened per corpus file (`jl4/tests/Main.hs:541–556`), so adding the key re-blesses the `.schema.golden` files that carry a schema, 41 of 566 at `c6d081622`.
That count is re-measured when the key is built; at this branch's base, `f3e8de0ae`, 43 of 580 `.schema.golden` files carry a schema.
Today the CLI schema publishes inputs with `required` and `default` (`JsonSchema.hs:156–158`); this changes nothing already published.

## 5. Evaluation

### 5.1 Precedence

Within one node: **asserted > derived > presumed.**
Supplied is the leaf case of asserted.
An asserted node is not derived at all: its definition's body is not evaluated, and nothing under it is forced on its account, exactly as a group with a value does not consult its children.

### 5.2 Reporting

A presumption is listed under `presumed`, and an assertion under `asserted`, when and only when it is forced.
Today this is three sites: the decoder's fill sites register a filled input when they allocate it (`Machine.hs:4917–4926`); `evalDecide`'s nullary clause registers a definition listed in `presumableDefs` when it allocates it (`Machine.hs:6342–6351`), which a `WHERE` local reaches through `evalRecLocalDecls` and `evalLocalDecl` (`:6122–6128`, `:6319`); and `evalRef` reports a registered value on its first force (`notePresumedForce`, `:472–483`, `:6010–6014`).
An assertion registers at the second site, with origin _asserted_, and is reported at the third (§9).

### 5.3 Refusals, before evaluation

Refused by name, naming every offender in one message as `missingFieldsMessage` does today (`Machine.hs:4899–4908`):

- an assertion on a `@nonassertable` node: "`offence made out` is a conclusion: it cannot be asserted, only worked out";
- an assertion on the root: the same words;
- an assertion on a node inside an imported module, or on a site inside a recursive definition or inside a helper the rule passes as a value (§3);
- an assertion on an atom with a copy at a written site that unfolds to several atoms, naming the helper (§3);
- an ambiguous name or bare-name shorthand, naming the atoms, and a label two atoms share, naming their ids (§3.1);
- an assertion on an application of a `@nonassertable` definition;
- a key that is no published address and, parsed as an L4 expression in the exported rule's scope, does not parse, does not check, or keys to no atom of the unfolding; each is answered with the canonical label it most likely meant (§3.1);
- an assertion sent as `null` on a node whose type is not a `MAYBE`.

In the service these are **422**, as a missing, `null` or unknown input is today (`DataPlane.hs:764–776`; `UNKNOWNS-BACKEND-CONTRACT.md:108`, `:121`); in `l4 batch` they are row errors with `status: error`; `--validate-only` reports them without evaluating.

### 5.4 A left-out input is an unknown, and what that stacks on

Door number two depends on this: an asserted node's inputs are never reached, so they must be allowed to be left out, and today `l4 batch` and the service's direct path refuse them at decode (the review's probe: `{"married": true}` alone is refused naming `single`, `divorced` and `widowed`).

**What exists at `c6d081622`.** No undetermined outcome: `ReducedUndetermined` is not in the tree and `l4 batch`'s row statuses are `error`, `refused` and `success` (`Batch.hs:443–469`).
#556 (merged into `unstable` on 2026-10-09, merge commit `a8ec02a81`) builds both, as `UNKNOWN-EVALUATION-SPEC.md` §8 step 3: a `Stuck` that reaches the directive boundary becomes the undetermined outcome on every surface, with U7b's default report, "I needed to know the value of …", and in `l4 batch` a row status `"undetermined"` that never trips stop-on-error (UES `:585`, row 55 at `:742`).
**This contract stacks on #556, which has landed; the line numbers above are still at `c6d081622`, the base the measurements were taken on.**

**What this document asks for, and where it is already written.** An input of the request that is left out and that nothing fills is bound to an **unknown**, so that evaluation proceeds under U1 and an answer that rests on it is undetermined, naming it, instead of a decode-time refusal.
Under soft, "nothing fills" means no default and not a `MAYBE`; under hard it also means a default withheld (T4) and a `MAYBE` not taken as `NOTHING` (T1b).
UES §8 step 6 already lists exactly this as its two dependencies, "W1's placeholders extended to every input that is not a `MAYBE`, and lazy binding on the direct path, neither of which has a W number" (`:1136`), and row 55 already rules the batch outcome (U7b).
Steps 4 to 7 are parked under MOTHBALL (`:977`), so **the open item was un-parking those two dependencies**, which is Meng's (§13); nothing here is new scope or a new choice.
**RULED 2026-10-10.** Meng marked `accept` on bench card C1 (Presumption and Assertion, `claude.ai/artifact/M9L8KvYihHAoUgwHrqWevm`, collection `l4-presumption-assertion-1010`) at 21:31:14Z, with no note; read from the store on 2026-10-11. The ruling, as the card printed it: un-park UES §8 step 6's two dependencies, built on the post-#556 `unstable`, as §5.4 states them; `--validate-only` keeps naming every gap, as a warning where it is a refusal now (a change of status and exit code that the PR lists with the tests); the listed tests and the tutorial page change in the same PR; for `l4 batch` the placeholder is new work in its own wrapper. The card's corrections, printed on it: W1 is jl4-service only, and §5.4's "already generate" was wrong for batch; it is one tutorial page cited twice, not two; `tests-cli/Main.hs:1792` pins a behaviour, not wording; `--validate-only`'s change is of status and exit code, not wording only; T3 (TU-wire-b) had already ruled eager refusal stays only on the direct path, so TY `:292` and UBC `:233` were wrong to call this new scope. How it would be built is `REQUEST-BINDER-SPEC.md` §3.2 (one root assume), slice S3, proposed and not built.

_Superseded 2026-10-11 by `REQUEST-BINDER-SPEC.md` §3.2:_ the placeholder is one root assume, an `ASSUME` added to the module by the binder and named by the input or field itself, at every surface, so the three sites below collapse to one arm of `fillDecision`; the text is kept to show what each surface does today.

**How each surface gets there.** There is no expression that stands for an unknown (`Machine.hs:6329–6330`), so the placeholder is a generated `ASSUME`:

- the wrapper path already generates `` ASSUME `x (not supplied)` `` for a left-out `BOOLEAN` (`CodeGen.hs:88–100`, W1); _corrected 2026-10-11:_ `l4 batch` does not, as card C1's own correction says, and never will, since the binder removes its wrapper; the dependency extends it to every type that is not a `MAYBE` (today a left-out `DATE`, `TIME` or `DATETIME` is refused by `wrapperDeclined`, `Jl4.hs:1333`, `:1344`);
- the direct path has no request decode and refuses inside jl4-service's own fills (`Jl4.hs:543`, `:595`, `:678`; `requestRecord = Nothing` there, `:792`), so it synthesizes the same `ASSUME`, or falls back to the wrapper path, for a left-out input;
- MCP is the flat path of the service and follows it.

`Machine.hs:4899–4908` (`missingFieldsMessage`) is reached only by a decode, which on the request side is the wrapper's `InputArgs`; a `JSONDECODE` the rules make keeps today's refusal.

**What this keeps and what it changes.**

- `--validate-only` follows UES step 6's recorded assumption: it warns on an absent or `null` input without marking the row invalid (`:1150`), and still names every such input in one run.
- A batch row that rests on a gap has `status: "undetermined"` rather than `"error"`; the service answers with #556's undetermined response and its `report`.
- Every test that pins the eager "Missing required field" or "missing required parameter" text for an input the rule reads changes: `tests-cli/Main.hs:1573`, `:1730`, `:1735–1739`, `:1778`; `IntegrationSpec.hs:553`, `:562`, `:564`, `:575`, `:599`, `:601`, `:689`, `:713`, `:750–755`, `:800`, `:840–851`, `:3025`, `:3026`; the `--validate-only` ones (`:1496`, `:1580`) change only in wording.
- Two tutorial pages quote the eager batch output and are the changer's to fix in the same PR (repo `CLAUDE.md` §7): `doc/tutorials/section-given/what-a-section-needs-to-know.md:298`, `:409`.

### 5.5 Inside the rules

Presumption mode is a property of a request, and a construction inside the rules has no request (T4b).
A `WITH` that omits a defaulted field was refused in every mode before W4 and W5 (`TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2), and is filled in every mode now (`../PRESUMPTION-SCENARIOS.md` §2.5 measures both).
This document does not change that; it notes that a fill taken at a named site is listed under `presumed` as `WITH Record: field` **in both modes** (O1, ruled 2026-10-11), which is the right disclosure.

### 5.6 The ladder's evaluators and the query planner

Neither evaluator over the ladder tree honours a value on a group today: `eval.ts` reads its assignment only at a `UBoolVar` (`l4-ladder-visualizer/src/lib/eval/eval.ts:99`) and evaluates every `And`/`Or` child (`:165`, `:190`), and the query planner's `BoolExpr` has only variable atoms (`UNKNOWN-EVALUATION-SPEC.md:205`).
U10b replaces `eval.ts` with a call to the Haskell evaluator, so this document asks nothing of it.
An assertion reaches the ladder as a `valuation` entry on the node, which `ladder-core`'s `nodeValue` already treats as an override (`layout.ts:244–249`), plus the `asserted` set of §2 for drawing.
For the planner an asserted node is an atom with a fixed value; that is future work and not specified here.

## 6. The annotation

> What is built of it, for a reader who starts from `main` (checked 2026-12-29): [the mark, on which nothing acts](../../as-built/writing-forms.md).

```l4
@nonassertable
`offence made out` MEANS `did the act` AND `had the intent` AND NOT `has a defence`
```

- **Placement.** On a definition: a module- or section-level `MEANS`/`DECIDE`, or a `WHERE` local (which parses today, per the review's probe; as built, the mark is ignored there, with a warning).
  On anything else (a `DECLARE`, a `GIVEN`, an `ASSUME`, a directive) it is a check error: "`@nonassertable` marks a named step; `x` is an input".
- **Lexing and parsing.** Its **own** token and its own field on the definition's annotation.
  It must not be modelled on `@nonexhaustive`, which the parser folds into the `@desc` text and `Export.isNonexhaustiveDecide` recognises by its leading word (`Parser.hs:189–198`; `Export.hs:165–166`); copying that would let `@desc nonassertable …` mark a node silently (the review measured the same with `@desc nonexhaustive`, and `@desc nonassertable` on a `WHERE` local checks today).
  Exactprint round-trips it.
- **Checking.** The placement check above (built), and the schema omission (§4.3); the refusal (§5.3) is the request decoder's (neither is built).
- **The root** is nonassertable by construction in our evaluators; the annotation on it is permitted and redundant, not an error.
- **Projection.** The annotation travels with the program.
  To s(CASP) and Blawx it means the node is not `#abducible`; today only inputs are declared abducible (`BlawxAssumeSpec.hs:159–168`), and §8 says what default-open does there.
- **Spelling.** `@nonassertable` is Meng's word (2026-10-09); `@conclusion` was offered and not taken.

## 7. A presumption on a named step: ruled, not built

**RULED 2026-10-11.** Meng marked `accept` on bench card C2 (Presumption and Assertion, `claude.ai/artifact/M9L8KvYihHAoUgwHrqWevm`, collection `l4-presumption-assertion-1010`) at 13:37:34Z, option A, with the note "Accept A, gated on REQUEST-BINDER-SPEC slice S3 landing (C1, accepted), without B."; read from the store by 2026-10-12. The ruling, as the card printed it: accept A, gated on `REQUEST-BINDER-SPEC.md` slice S3 landing (C1, accepted), without B; semantics as below (derive when the definition decides; presume under soft when the derivation is unknown; under hard the presumption is withheld and the node is an unknown, stuck only when forced; an assertion beats both; listed under `presumed` when forced; a literal of the result type); two printed conditions: the ladder's `types.ts:38` and §2's drawing row are amended with it, and the provenance gap on a tautological residual is listed as known until UES §8 step 4; B, the lint, is dropped as an option, because it is unsound; G1 stays a documented gap on the `TYPICALLY` reference page. The card printed "a literal of the result type until #557 lands, then whatever R8 rule 3 allows"; Meng's ruling in chat on 2026-10-12 (word HAIRCUT: `TYPICALLY` takes only a literal, a number, a string or a nullary constructor, reversing R8 rule 3's expression default) makes that simply a literal of the result type. Nothing in it is built.

It is here because Meng's own ask includes "we might want to write an L4 program that says typically one of those three is true".

```l4
`unmarried` MEANS single OR divorced OR widowed TYPICALLY TRUE
```

**No ruling before C2 covered it.** T1's "a `TYPICALLY` on a `MEANS` field becomes a check error" (TYPICALLY spec `:275`) is about a computed field of a record, `f IS A T MEANS expr` inside a `DECLARE`, which desugars to a synthetic definition (`Desugar.hs:265–267`), and #551's error names exactly that case.
A `TYPICALLY` on a definition is a parse error today (`../PRESUMPTION-SCENARIOS.md`, `v3-typically-means.l4`) and until C2 was ruled neither way.

**Semantics, as ruled.**
Derive when the definition decides; when the derivation is unknown, presume under soft, and under hard withhold the presumption, so that the node is an unknown, stuck only when forced; an assertion beats both.
Listed under `presumed` when forced, by the node's name.
Only a literal of the node's result type (`isTypicallyLiteral`, `TypeCheck.hs:2044`), which is no limit of this proposal: HAIRCUT (2026-10-12) made literal-only the rule for every `TYPICALLY`.
The ladder's `defaults` map gains group entries, and `types.ts:38` and §2's drawing row are amended in the same change.
A known gap until UES §8 step 4: a tautological residual such as `x OR NOT x` would be listed under `presumed` rather than as derived, the same value with the wrong provenance.

**What works today instead** is route 2 of `../PRESUMPTION-SCENARIOS.md` §1: a `TYPICALLY` input read only in the `NOTHING` arm.
**What is wrong today** is G1 there: an author's `WHEN NOTHING THEN TRUE` is the same presumption, unreported; it stays a documented gap on the `TYPICALLY` reference page (C2).
The alternative, a lint on an arm under `NOTHING` that returns a literal other than `NOTHING` (PRESUMPTION-SCENARIOS §5.3), is dropped (C2): it cannot tell "none" from "unknown", and `WHEN NOTHING THEN TRUE` is the shape of the prelude's own `isNothing`.

## 8. Exporters

Each exporter does three things: lowers assertable nodes, lowers `@nonassertable`, and says in its fidelity report what it did.
`../PRESUMPTION-SCENARIOS.md` §8 has the per-target reasoning; this is the obligation, corrected against each exporter's source.
An assertable node in the rows below is a nullary one: by C6b's sixth condition (§3) no exporter lowers an application's atom as assertable in this version, and each fidelity report says so.

| target          | assertable node                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        | `@nonassertable`                                 | report                                                                                                                                                             |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Catala          | a `context` marking is on a **scope variable** (`Catala/Lower.hs:1293–1296`), so an assertable node becomes a `context` variable of the exported rule's scope, defined from the node's body; a `WHERE` local lowers to `let … in` today (`:1745–1750`) and is lifted into the scope instead; a node inside a non-exported helper, or a module-level node that such a helper reads (a helper lowers to a toplevel, which can read no scope variable, `:18–23`, `:1356–1359`), and a local nested in a `CONSIDER` arm that reads the arm's pattern variable (the review's probe `WHEN JUST b THEN doubled WHERE doubled MEANS b TIMES 2`), are not assertable in Catala                                                                                                                                                                                                                                  | lowered as today                                 | fidelity notes name each lift and each node left unassertable                                                                                                      |
| Blawx / s(CASP) | `WHERE` locals are already lifted into predicates (`Relational/Lower.hs:1302–1314`; `Blawx/Lower.hs:1997–2016`); `#abducible` for each assertable node beside the inputs                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               | not abducible                                    | the `.blawx` fidelity notes; `BLAWX-EXPORT-SPEC` §5.1's "dropped, disclosed" for `TYPICALLY` stays a ruling until built                                            |
| OpenFisca       | **refuses `WHERE` outright** today (`OpenFisca/Lower.hs:384`, `:397`), so a `WHERE`-local node cannot be lowered at all; a module-level node is native: an input set on a variable suppresses its formula                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              | **cannot be expressed**; the limits page says so | OpenFisca has no fidelity report (TYPICALLY spec `:68`); `doc/exports/openfisca.md` carries both limits                                                            |
| docassemble     | each zero-`GIVEN` `WHERE` local already gets a `code` block (`Docassemble/Lower.hs:16–17`); an assertable node adds a `question` for the same variable                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | `code` only                                      | `DA-TYPICALLY`'s sibling note (`:794–799`)                                                                                                                         |
| DMN / dmn-md    | DMN **inlines** `WHERE` locals today (`Dmn/Lower.hs:697–699`; `Relational/Lower.hs:1306`; `peelLocals`, reported as `D-INLINEDLOCAL`) and lowers a module-level nullary `MEANS` to a decision of its own (`jl4/examples/dmn/expected/bkm.dmn:52`); **as ruled (C5, below)**, every assertable node, a `WHERE` local or a module-level one, is its own decision under both flavours: under `--flavor kie` no input is emitted, since a value supplied under a decision's own name pre-empts it (measured, undocumented engine behaviour); under `--flavor camunda` an input `<name> asserted` is emitted and the decision's body is wrapped as the literal expression `if <name> asserted != null then <name> asserted else <body>`, so there is no hit-policy guard and no UNIQUE question (argued, not built); a local nested in an arm, or one `peelLocals` refuses today, stays unassertable in DMN | no lift, no input                                | the fidelity report lists every lift and every input, under a new advisory code, and every node left unassertable; the limits page says which engine honours which |
| BPMN            | through the decision it calls                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | as DMN                                           | as DMN                                                                                                                                                             |
| yscript         | unmeasured; T5b makes yscript refuse a module whose exported rule reads a defaulted input (#550); probe before deciding                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | unmeasured                                       | none exists; the limits page                                                                                                                                       |
| jl4-mlir        | refuse a request carrying `assertions` with a clear error until the marshaller carries them                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | n/a until then                                   | `jl4-mlir/README.md`'s divergence list                                                                                                                             |

**Three rows must not be silent.** OpenFisca loses `@nonassertable` and `WHERE`-local nodes and has no report; DMN lifts assertable nodes into decisions, gains inputs the author did not write under `camunda`, and under `kie` rests on engine behaviour KIE does not document; Catala lifts locals into the scope and leaves helper and arm-nested nodes unassertable.
Each is written on the exporter's limits page in `doc/exports/` in the same change that lowers it.

**RULED 2026-10-11.** Meng marked `accept` on bench card C5 (Presumption and Assertion, `claude.ai/artifact/M9L8KvYihHAoUgwHrqWevm`, collection `l4-presumption-assertion-1010`) at 13:39:57Z, option A, with no note; read from the store by 2026-10-12. The ruling, as the card printed it: lift every assertable local into its own decision under both flavours, and treat module-level nodes the same, so the DMN row above stops being `WHERE`-only; under `kie`, emit no input, and the limits page says "assert by supplying the decision's name" and names KIE's pre-supply as measured, undocumented behaviour; under `camunda`, emit an input `<name> asserted` and wrap the decision's body as a literal expression, `if <name> asserted != null then <name> asserted else <body>`, so there is no hit-policy guard and no UNIQUE question (argued, unbuilt); the name collision the exporters feared is excluded by §3.1's uniqueness; every lift and every input in the fidelity report, with a new advisory code; a local nested in an arm, or one `peelLocals` refuses today, stays unassertable and is listed; the limits page says which engine honours which, and that an omitted input read by any other decision still fails. The card's KIE behaviour was measured on KIE 8.44.0.Final with `etc/kie-dmn-check`; its Camunda behaviour is the bench skeptic's run, which the card's author did not repeat. Nothing in it is built.

## 9. The evaluators, seam by seam

**Revised 2026-10-11 (BINDWEED, `REQUEST-BINDER-SPEC.md`).** The seam below replaces the `EvalConfig.assertions` seam this section carried from 2026-10-09, which §14 keeps for the record.
That seam was chosen because two surfaces, the service's wrapper path and `l4 batch`, evaluate generated source text through Shake with `noRootFills`, so no pass over the compiled module could reach them (§14, round two).
`REQUEST-BINDER-SPEC.md` removes that reason: one binder in `jl4-core`, promoted from the service's direct path, binds every ordinary request on the AST, and `l4 batch` calls it per row on a precompiled module.
Nothing here is built; the binder's slices S1 to S3 land first, and S4 is this section.

- **jl4-core: the seam is the binder's rewrite, and an assertion is a root fill.** The binder would replace each read `ASSUME` at its own address with a `DECIDE` of the supplied value, as `evaluateDirectAST` does today through `rewriteModuleAssumes` (`Jl4.hs`, `Export.hs`), keeping the definition's `Resolved` and `Unique` so that every reader, a helper included, finds the value there.
  An asserted node is handled by the same pass, generalised from `Assume` declarations to the nullary `DECIDE`/`MEANS` definitions §3 admits: the definition's body becomes a reference to a root fill holding the asserted value, decoded from the request's JSON at the node's result type (`fnLiteralToExprTyped`), and the signature is kept.
  Because the body is replaced at the definition and not at a call site, a discharged definition that takes section inputs as trailing parameters is pinned on every application, and a `WHERE` or `LET … IN` local is pinned on every activation, which is what §3 promises; for locals the pass descends into definition bodies, which today's `rewriteModuleAssumes` does not (`goDecl` walks sections and declarations only); and a `WITH`-application that supplies an asserted node's implicits is turned into a plain application, so an assertion beats an inner `WITH` (assumed, not ruled; `REQUEST-BINDER-SPEC.md` §3.4 says why discharge would otherwise leave it for the evaluator to refuse).
  The root fill carries a new `PresumedOrigin`, `FromAssertion`, in the one `presumed` log, so that `evalRef` reports it on first force as it reports a default (§5.2); `requestPresumed` gains a sibling `requestAsserted` that selects by that origin, and the catch-all excludes it.
  An application's atom (§3, C6b) is pinned by the same pass, applied to sites as well as bodies: a listing pass first walks the exported rule's unfolding as the ladder's `expandCall` does (`jl4-lsp/src/LSP/L4/Viz/Ladder.hs`), keys every application with `termKey` (`L4.Viz.AtomKey`) and remembers each atom's written sites, and the traversal then replaces every written site of an asserted atom by a reference to its root fill.
  A key that is not a published address is parsed as an L4 expression in the exported rule's scope, checked, and keyed with the same `termKey` (C6b's third bullet); neither `jl4-service/src` nor `l4 batch` calls an L4 parser on a request today (neither mentions `L4.Parser`), so that is new work, as is the key's normaliser for a field's selector applied with `OF` (§3.1).
  Nothing in `evalDecide` changes, `EvalConfig` gains nothing, and there is no `moduleUri` check: the pass runs over the main module the binder holds, which on the service is the pre-discharge `CompiledModule.compiledModule`, so "declared without a `GIVEN`" is read from the declaration.
  The checks that need the module (§5.3's refusals, the census of §3.1, the listing of each exported rule's atoms, and each node's result type) are the binder's, run in its validation mode once per module at deploy, at `--validate-only` and before the first row of a batch, and again per request.
- **jl4-service.** `assertions` is a field of the binder's `Request` (`REQUEST-BINDER-SPEC.md` §3.1), built from the wire on every path: `/evaluation` beside `arguments`, `/batch` from a case's `@assertions`, MCP from its declared object argument (§4.1); `asserted` in `ResponseWithReason` beside `presumed` (`Api.hs`); `@asserted` on batch cases and in the batch response schema; the OpenAPI document's request schemas publish `assertions` beside `presumption`, and its response schema requires `@asserted` beside `@presumed`; `parametersFromExport` (`Compiler.hs`) and the inspector's copy carry `assertable`; the README's envelope section.
  The DEONTIC-with-events wrapper decodes its arguments through the binder and keeps its `#EVALTRACE` generator until that application is built as AST; while it does, a request carrying `assertions` to it is refused with a clear error, as jl4-mlir refuses them (`REQUEST-BINDER-SPEC.md` §3.5; assumed, not ruled).
- **`l4 batch`.** `@assertions` row key and `@assert:` CSV column (§4.1), read by the row adapter into `Request.assertions` before the binder sees the row, so nothing is stripped from a decode: after the binder's slice S2 there is no per-row wrapper and no `InputArgs` decode; `asserted` in the envelope; `--validate-only` is the binder's validation mode and names the §5.3 refusals and, after §5.4, warns on a left-out input.
- **jl4-mlir.** Refuses `assertions` until the marshaller carries a second argument set; the README's divergence list gains the row.
- **Ladder.** `asserted` set in `ViewSpec` (§2); palette entry; `l4 render --format plan` lists assertable nodes.
- **Docs.** `doc/reference/types/TYPICALLY.md` is current after W2/W3, bar one drift: it says a `null` is always refused, where a `null` on a `MAYBE` fact is `NOTHING` (PRESUMPTION-SCENARIOS §2.6), fixed in the revision step; a new reference page for `@nonassertable`; the service README; the batch page; the pages that quote a `presumed` envelope; and the tutorial's final home under `doc/tutorials/`.

## 10. Tests that prove it

- jl4-core: an asserted `WHERE` local is not derived (its definition's body would error if evaluated); `asserted` lists it only when forced; `@nonassertable` refused by name; the root refused; a node inside an imported module and an ambiguous name refused; `null` on a non-`MAYBE` node refused and on a `MAYBE` node asserts `NOTHING`; precedence over a `TYPICALLY` on an input the node reads; a recursive rule's local pinned on every activation; a helper's local asserted by name.
- jl4-core, applications (§3, C6b): two copies of one atom, in the rule's body and inside a helper, pinned by one label; one helper applied to two arguments gives two labels; a site under a binder it reads is one atom per binding, and one under a binder it does not read is one atom with its copies elsewhere; a lambda-wrapped site is a different atom from the call that consumes it; a label stable across an edit elsewhere in the module; an ambiguous bare name refused naming the labels; a site inside a recursive definition refused; a shared site refused naming the helper; a helper passed as a value refused; a path-repeated atom flagged `repeated`; an application of an imported definition; the schema's `id` equal to the expanded ladder's `atomId` for every drawn box; `claimant OF c` and `c's claimant` one atom; one proposition sent in several spellings (with `OF` and without, a field opening, `c's`) reaching one atom through the parse; a refused key answered with "did you mean" and the canonical label; one request end to end that asserts an application and leaves its inputs out.
- jl4-service: the same over HTTP on the direct path, and the refusal on the deontic wrapper while it survives; `presumption: hard` plus an assertion succeeds; `/batch` cases carry `@asserted`; MCP `@assertions`; schema carries `assertable`; a 422 for each §5.3 refusal; a module with an input named `@assertions` refused at deploy for the surfaces that reserve it.
- `l4 batch`: `@assertions` row and `@assert:` column; a row asserting a nonassertable node is `status: error` and the others proceed under `-c`; `--validate-only` still names every left-out input.
- The unknown binding, now that #556 has landed, on `../PRESUMPTION-SCENARIOS.md`'s `alice.l4` with `chain.json`, `-e "adult presumed"` (the rule's name when the run was made, and `adult with fallback` since 2026-12-04, see `../PRESUMPTION-SCENARIOS.md` §9; the file's default export is `adult derived`, `Export.hs:180`), under hard: Bob's and Carol's rows answer; Alice with `birthdate` left out is undetermined naming `person.birthdate` (a `CONSIDER` on a term is stuck naming its inputs until step 5, UES `:361`, which needs the decoder's unknown to carry its path); Alice with `birthdate: null` is undetermined naming `is adult`; Alice with a known birthdate answers `true`.
  And the tests §5.4 lists rewritten to the undetermined status and report.
- Exporters: one fixture per row of §8 with a fidelity note asserting what was emitted, and the DMN lift.
- Ladder: a node with an entry in `asserted` renders as told.

## 11. Impact assessment, first cut (measured 2026-10-09 at `c6d081622`; corrected after two reviews)

| surface                             | change                                                                                                                                                                                                                                                                                                                                                                          | additive or breaking                                                                                                                                                | what proves it                                              |
| ----------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| L4 source corpus                    | none required: by the C6b design note's typed census (`c6b-measure` at `72044c7b9`), `canon/` has 3,777 definitions of which 1,600 are parameterised, `legal/` 163 of which 69, `ok/` 2,228 of which 738; under §3 as ruled the nullary ones are addressed by name and the parameterised ones by the label of each application's atom, with no edit; `@nonassertable` is opt-in | additive                                                                                                                                                            | `jl4-test` unchanged, except the schema goldens (next rows) |
| `TYPICALLY` uses                    | 11 files / 50 lines in `ok/`, 3 / 9 in `canon/`, 0 in `legal/` and `libraries/`; `TYPICALLY NOTHING` appears in **no `.l4` file** and twice in `jl4-service/test/TestData.hs:855`, `:878`, which retiring it would have upgraded; C3 kept it (§13)                                                                                                                              | additive                                                                                                                                                            | the grep                                                    |
| `not-ok` sources and goldens        | 9 `.l4` sources / 24 lines and 12 golden files / 34 lines mention `TYPICALLY`; untouched unless §7's build (ruled, C2) adds a new error                                                                                                                                                                                                                                         | additive unless §7                                                                                                                                                  | `jl4-test`                                                  |
| `presumed` producers and publishers | `DataPlane.hs`, `Types.hs`, `Backend/Api.hs`, `Backend/Jl4.hs`, `OpenApiDoc.hs:428`, `:448` (which requires `@presumed`), `Schema.hs:406` (which lists it), `Batch.hs`, `IntegrationSpec.hs`, `tests-cli/Main.hs`; no corpus golden captures a `presumed` envelope (`grep -rl '"presumed"' jl4/examples` is empty), and the pages that quote one in `doc/` are re-measured      | additive: a new sibling key; old clients ignore it                                                                                                                  | the quoted envelopes re-run                                 |
| request decoding                    | new optional `assertions` key, with one reserved spelling per surface (§4.1, ruled C4); refusals of §5.3; a parser for request keys bound to the exported rule's scope (§3.1, C6b), which the request path does not have today                                                                                                                                                  | additive, except that a module with an input named like a reserved spelling is refused on that surface                                                              | service and batch tests                                     |
| the unknown binding (§5.4)          | decode-time refusal of a left-out request input becomes an unknown, in both modes, on batch, both service paths and MCP; an answer that rests on it is undetermined; stacks on #556 (merged) and un-parks UES step 6's two dependencies                                                                                                                                         | **breaking** for a client that relied on an eager refusal, for the test sites §5.4 lists, and for two tutorial pages that quote the eager text                      | the §10 rows                                                |
| OpenAPI / schema                    | `assertable` key at four of the five `Parameters` builders (jl4-mlir leaves it out); `assertions` in the request schemas beside `presumption` (`OpenApiDoc.hs:348–349`, `:407`; `Schema.hs:373`); `@asserted` required beside `@presumed` in `OpenApiDoc.hs:448` and listed in `Schema.hs:406`                                                                                  | additive; re-blesses the 41 corpus `.schema.golden` files that carry a schema                                                                                       | `jl4-service` schema tests and `jl4-test`                   |
| exporters                           | §8 lowerings and report rows; OpenFisca, DMN and Catala limits pages                                                                                                                                                                                                                                                                                                            | additive; DMN lifts assertable nodes into decisions and, under `camunda`, emits inputs the author did not write, disclosed (C5); Catala lifts locals into the scope | fixtures per row                                            |
| jl4-mlir                            | one refusal and a README row                                                                                                                                                                                                                                                                                                                                                    | additive                                                                                                                                                            | its test                                                    |
| the `TYPICALLY` reference page      | one drift (`null` on a `MAYBE`), fixed in the revision step; the four sources added when built                                                                                                                                                                                                                                                                                  | docs                                                                                                                                                                | `doc/test-docs.sh`                                          |

## 12. What this document supersedes, once recorded

Per repo `CLAUDE.md` §4, nothing is decided until the owning document says so; the revision that carries this document made these edits, and this list records what they were.

- `TYPICALLY-ONE-BEHAVIOUR-SPEC.md`: T6's "every service response" gains the sentence that `asserted` is listed by the same rule; TU-wire-b's "lazy binding there is its own work item" is pointed at §5.4 here, with the note that §5.4 extends it beyond the direct path; T1 is unchanged, and §7 here is recorded as a question T1 does not reach, and is ruled on bench card C2 (§7).
- `UNKNOWN-EVALUATION-SPEC.md`: §5 carries the §7 ruling of PRESUMPTION-SCENARIOS as a ruling with its date and Meng's words (done); §5's "a presumption is a question not yet asked" (`:871`) is joined by "an assertion is an answer given"; U9's three absences are unchanged; U10 notes the `asserted` set.
- `UNKNOWNS-BACKEND-CONTRACT.md`: its §6 gains a subsection "after the presumption-assertion design" from §8 here; it rules nothing and is not rewritten.
- `RUNTIME-INPUT-STATE-SPEC.md`: marked superseded by this document and `UNKNOWN-EVALUATION-SPEC.md` §5; its four cells are DESIGN §22's and are kept as the reference for the interview layer.
- `ladder-diagrams-2026/DESIGN.md`: §19 gains "an override from a request is an assertion (CONTRACT §2)"; §26.3 gains the `asserted` set; `types.ts:38` is cited as true until §7.
- `SURFACE-SUGAR-CLUSTER-2026-09.md` D7.3 and `IMPLICIT-PROPS-DESIGN.md` R8: unchanged by this document; C3 (2026-10-11, §13) kept D7.3 as ruled, so the amendment that item named is not made.
  R8 rule 3's expression default was reversed in chat on 2026-10-12 (HAIRCUT: `TYPICALLY` takes only a literal); that is owed to `IMPLICIT-PROPS-DESIGN.md` §11.5, which carries R8, and this revision does not record it there; here it touches only §7's literal clause.

## 13. Non-goals and open rulings

Non-goals of this version:

- asserting a node inside an imported module (§3); an application of an imported definition is in;
- a wire spelling for a nested `MAYBE` (`JUST NOTHING` cannot be sent today; PRESUMPTION-SCENARIOS §2.6 measured it); the interview-state distinction stays as T3's absent/`null`;
- an abductive query mode: that is another engine's work, reached by export (§8);
- a contradiction detector between an assertion and the children it subsumes (DESIGN §19 defers it too);
- rendering the presumed and asserted event lists in a trace (§4.2);
- the per-rule specialisation that would lift the pin's two refusals, a shared site and a helper passed as a value (§3);
- addressing a site inside a recursive definition, by occurrence (§3);
- uniqueness of nullary names scoped by closure rather than module-wide (§3.1);
- exporter lowerings for an application's atom (§8).

Put to Meng, each a ruling and not a slice; every item is now ruled and marked where it is recorded:

- **§5.4, un-parking UES §8 step 6's two dependencies** (placeholders for every non-`MAYBE` input, lazy binding on the direct path), which MOTHBALL parked: **RULED 2026-10-10, accepted on bench card C1, recorded in §5.4**; already ruled in substance (U7b, row 55), breaking per §11, and stacked on #556, which has merged.
  _Note, 2026-10-11:_ `REQUEST-BINDER-SPEC.md` §3.2 makes the two dependencies one arm of the binder, built once; the ruling is unchanged and its breaking half is unchanged.
- **§3's narrowing** of the ruling's "every named derived node" to nullary, main-module, uniquely named nodes for the first version: **DECLINED 2026-10-11 on bench card C6, and RULED 2026-10-12 as option D, modified, on bench card C6b; both recorded in §3**, so the first version addresses applications too.
- **§7**: a presumption on a named step: **RULED 2026-10-11, A accepted on bench card C2, recorded in §7**, gated on `REQUEST-BINDER-SPEC.md` slice S3.
- **`TYPICALLY` on a `MAYBE`**: keep D7.3 (recommended after the bench skeptic corrected the premise: `TYPICALLY NOTHING` is the wire's `NOTHING` presumption extended to a `WITH`), or retire it as smucclaw#645 asks, amending D7.3 and R8 rule 3; under either, `lowerDefaultLit` gains a `NOTHING` arm (PRESUMPTION-SCENARIOS §5.2, bench card C3). **RULED 2026-10-11: B, keep D7.3, accepted on bench card C3.**
  **RULED 2026-10-11.** Meng marked `accept` on bench card C3 (Presumption and Assertion, `claude.ai/artifact/M9L8KvYihHAoUgwHrqWevm`, collection `l4-presumption-assertion-1010`) at 13:38:01Z, option B, with no note; read from the store by 2026-10-12. The ruling, as the card printed it: keep D7.3 as ruled, so a `MAYBE` field may be omitted at a construction only when declared `TYPICALLY NOTHING`; two conditions: give `lowerDefaultLit` a `NOTHING` arm, and say on the `TYPICALLY` reference page that `TYPICALLY NOTHING` extends the wire's `NOTHING` presumption to construction sites inside the rules. The card's correction, printed on it: `TYPICALLY NOTHING` is a presumption (T1b), and what the annotation adds is the single bit "may be left out at a `WITH`", which D7.3 made opt-in with the wire's `NOTHING` in view. So this question amends neither D7.3 nor R8 rule 3 (§12).
- **The reserved spellings** of §4.1 and `assertable` of §4.3: **RULED 2026-10-11, A accepted on bench card C4, recorded in §4.1**; C6b extends `assertable`'s entry (§4.3).
- **DMN lifting an assertable `WHERE` local into its own decision** (§8), against leaving such nodes unassertable there: **RULED 2026-10-11, A (revised, split by flavour) accepted on bench card C5, recorded in §8**.

## 14. What review changed (2026-10-09)

**Round one** found 28 problems, 7 overturning a sentence; each was re-verified against the tree before it was applied.
The overturned: "the picture decides" (U10b holds the ladder to the Haskell evaluator); "section `GIVEN`s do not make a definition parameterised" (discharge adds them as trailing parameters; the assertion now pins every application); the trace "records" a presumed event; the ladder's evaluators "already honour" a group override (neither does; U10b retires `eval.ts`); §7 "amends T1" (T1 is about a computed field; §7 is unruled); `fillInDefault` as the seam (it never enters a `WHERE`); and the lazy-binding test's expected rows.
The rest: line numbers at the new base; `energize` over-counts; `provenance` is a declaration-site mark, so the ladder gains an `asserted` set; a 0-ary `WHERE` local is drawn as a leaf; locals are re-allocated per activation; imported definitions are out of reach; `null` on a `MAYBE` node asserts `NOTHING`; MCP's flat arguments and the `/batch` endpoint's `@` keys; service refusals are 422; #551 then listed a `WITH` fill under hard only (it lists it in both modes now); `@nonassertable` must be its own token; OpenFisca refuses `WHERE`, Catala lowers it to `let`; `presumed` consumer list corrected; `TYPICALLY NOTHING` has two test-fixture uses; `not-ok` golden counts; the inverted test is `:1730`.

**Round two** found 20 problems, 4 overturning a sentence, and confirmed six of the seven round-one overturns resolved; the seventh (the trace sentence) is now resolved in §4.2.
The overturned: the `@` spellings "avoid a collision" (L4 accepts `@assertions` as a name; §4.1 now reserves per surface and refuses the collision); "one schema source" (three builders, §4.3); the seam as a pass over the compiled module (the Shake surfaces evaluate source text with `noRootFills`, so the seam is `EvalConfig`, §9); and Catala's "module-level `context` variable" (`context` marks a scope variable; helper nodes are unassertable there, §8).
The rest: hard mode versus the ladder was restated (and restated again in round four); addressing is by unique name, not by the exported rule's scope; W8's event is a list beside the trace; registration is at allocation and reporting at first force, three sites; the force-time refusal is a new message, not "the same text"; TU-wire-b covers the direct path only, and four tests pin one-run naming; DMN inlines locals and has 39 tables, 29 UNIQUE; `Schema.hs:406` lists `@presumed` and only `OpenApiDoc.hs` requires it; the lazy-binding test needs `-e "adult presumed"` (`adult with fallback` since 2026-12-04, `../PRESUMPTION-SCENARIOS.md` §9); and `doc/reference/types/TYPICALLY.md` is current bar the `null`-on-`MAYBE` sentence.

**Round three** found 30 problems, 4 overturning a sentence, on the sentences round two had changed.
The overturned: `q AND p` "refuses whatever `p` is" (U1 evaluates the right operand and U7b retired "decide mode"; §2 now states the ordering difference and §5.4 the undetermined answer); `evalDecide`'s nullary clause "reaches every module-level definition" (a discharged definition that reads a section input takes the closure clause; §9 now consults both); a forced left-out input "refused with a new message" (U7b makes it an undetermined row that never trips stop-on-error, and TU-wire-b binds an assumed term; §5.4 is rewritten around the unknowns stack); and "four tests" (the sites §5.4 lists pin the eager text).
The rest: `LET … IN` locals; the rule's own `WHERE` is in scope; MCP property names are sanitized, so its spelling is `assertions`; more schema builders; the OpenAPI request schemas; per-row `EvalConfig` in `processRow`; imports share the Shake config, so the `moduleUri` check; JSON decoded during the run; a separate `asserted` log; the peek gap; a local nested in an arm is unassertable in Catala and DMN; §13 now lists §3's narrowing.

**Round four** found 25 problems, 5 overturning a sentence, on the sentences round three had changed.
The overturned: `q AND FALSE` "undetermined on `q`" (under U1 it is FALSE whatever the order; the evaluator and the ladder agree there once #556 lands, and the installed binary and `c6d081622` are both stuck on it today); "the undetermined machinery of #553 and #554" (it is #556's, open; this contract stacks on it); "only the request's decode changes" (the direct path has no decode and refuses in its own fills; the placeholder is a generated `ASSUME`); "new scope" and "this document's choice" (UES §8 step 6 already lists both dependencies, parked under MOTHBALL, and row 55 rules the outcome; the open item is un-parking); and "four builders" (five, and the CLI's schema is goldened, so 41 files re-bless).
The rest: `Presumed v` is unbuilt provenance; an input counts in §3.1's census, since a local may share a section input's name; `DEONTIC` MCP tools nest `arguments`; the full list of test sites and two tutorial pages that quote the eager text; `--validate-only` warns per UES `:1150`; a module-level node a helper reads is unassertable in Catala; DMN callers send `null`; the closure clause recovers "declared without a `GIVEN`" from the pre-discharge module and binds through a fresh name; one log with origin _asserted_, not two; `@asserted` in `Schema.hs:406`; `@assertions` stripped before the wrapper decodes a row; the main module's URI on the config; the hit-policy sentences removed here and in `UNKNOWNS-BACKEND-CONTRACT.md` §6.3.

**Revision 2026-10-11 (BINDWEED, design review on Fable).** Meng asked whether `l4 batch` and `jl4-service` share an evaluator component; they share the evaluator and not the binding of a request to it, which exists three times (`REQUEST-BINDER-SPEC.md` §2).
§9 is rewritten around one binder in `jl4-core`: the `EvalConfig.assertions` seam, consulted in both `evalDecide` clauses with a `moduleUri` guard, is replaced by the binder's address-preserving rewrite with an assertion as a root fill of origin `FromAssertion`, which is the "pass over the compiled module" round two overturned, now sound because no ordinary surface evaluates source text any more.
§5.4's "how each surface gets there" is superseded by the binder's one root assume; §13's un-parking item carries a note; the rulings themselves, the wire of §4 and the exporters of §8 are unchanged.

**Recording 2026-10-12 (bench rulings C2 to C6b).** Each mark is recorded where its question is owned, as the status header lists.
§3 and §3.1 are rewritten from the C6b design note's proposed text as Meng's note on the card changed it: applications are addressed by the label of their R3 atom, option C's parse is an alias channel in this version, and the field-selector normaliser is a condition; §4.1 to §4.3, §5.3, §8, §9, §10, §11 and §13 follow, and §7 is ruled.
Sentences kept from earlier revisions still cite lines at `c6d081622`; the C4 ruling in §4.1 gives the current lines for §4.
