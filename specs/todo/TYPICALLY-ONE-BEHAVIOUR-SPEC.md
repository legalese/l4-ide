# `TYPICALLY`: one behaviour

Status, checked 2026-12-29 against `unstable` 3e958e4345: the two words are removed, and no default value is to be built.
What §4.1 made for the inputs that a request leaves out is still there, for a `MAYBE` input: the switch `--presumption soft` or `hard` of `l4 batch` (`presumption` in a request to the service), the list `presumed` in every answer, and what is said of a `null` and of a name that matches no input.
Since legalese/l4-ide#1448 was merged on 2026-12-26 the checker refuses every `TYPICALLY` (`check/typically-removed`) and every `WITHAL` (`check/withal-removed`), and says what to write instead; the replacements are on the page `doc/reference/types/defaults-without-typically.md`.
`main` has neither word, nor the switch or the list.

> (Older, from here to the end of this block.) Ruled for removal on 2026-12-10, and not yet removed.
> Meng later called this decision a deprecation (2026-12-11).
> `TYPICALLY` was still in `unstable` and in its prereleases on 2026-12-20.
> `main` and the stable releases have no keyword and no type checking for it; `main` carries only TypeScript that reads a `typically` field of the ladder data, and comments and specs that name it (checked 2026-12-20 on `unstable` at `ee213e656` and `main` at `632d1af83`).
> GM proposed on 2026-12-10 to record that `TYPICALLY` is to be removed, and Meng approved it, adding:
> "Let's tag the branches so that we can come back to resume work on TYPICALLY if we ever change our mind.
> But for now let's resolve to build alternative ways to achieve the same way of doing a default.
> There's potentially a lot to unwind -- the typically spec has coupled together with a bunch of other language features Iirc."
> Correcting that the same day: "Sorry not the same way of doing a default but allowing the author to specify default values"
> So what has to be replaced is an author's ability to specify default values, not the way `TYPICALLY` behaves.
> The first alternative, record update (`x BUT WITH field IS value`, `RECORD-UPDATE-SPEC.md`), was merged into `unstable` in legalese/l4-ide#995 on 2026-12-11; the removal of `TYPICALLY` is a later change.
> This supersedes every ruling here and elsewhere that assumes `TYPICALLY` stays, including the 2026-12-09 ruling on payload-field defaults (legalese/l4-ide#990).
> legalese/l4-ide#990 and #809 are not to be merged; #552 and #550, drafts of the same feature, are not to be merged either.
> To resume the work, start from the tags under `archive/typically/`; `archive/typically/unstable-2026-12-10` is `unstable` with the feature as merged.
> Deprecation warning, in the change that adds this line (2026-12-26): each `TYPICALLY` clause draws `lint/deprecated-typically` and each `T WITHAL` draws `lint/deprecated-withal`, each in four lines that name the use and point at `doc/reference/types/defaults-without-typically.md` for what to write instead; the warning changes no answer, and the removal has no date and no release.
> 2026-12-26: the reference pages and the authoring skill say "deprecated, to be removed" and teach the replacements (`doc/reference/types/defaults-without-typically.md`); the removal itself is later and not dated.

**Status:** proposed; W1 built 2026-10-01 in legalese/l4-ide#530; W2 and W3 built 2026-10-02 in `feat/typically-w2w3` (legalese/l4-ide#539, merged 2026-10-06), with the minimum of W8 they need and the checking half of W5 (§4.1); W4, W5, `T WITHAL` and the payload fields of an enum constructor built 2026-11-17 on `feat/typically-in-file` and merged in legalese/l4-ide#840 on 2026-11-24 (§4.2); W8's trace rendering (the text trace, the service's reasoning tree and the graph) and W11 (the `NOTE:` line) carried 2026-12-03 from legalese/l4-ide#552 onto `unstable`, not merged (§4.4); W7 withdrawn by HAIRCUT (2026-10-12, §4); W9's exporter work re-built on `feat/typically-w9r`, not merged; W6 not built; the bench of 2026-11-17 ruled U1 to U4 (§4.2).
This spec is an implementation plan, not a new design.
The design was ruled on 2026-09-04 as **R8** (`IMPLICIT-PROPS-DESIGN.md` §11.5) and extended on 2026-09-06 by **D7.3** (`SURFACE-SUGAR-CLUSTER-2026-09.md`).
R8 is the owning ruling, and anything this spec settles is recorded back there (repo `CLAUDE.md` §4).
This file adds three things: a measured census of where the behaviours still disagree (§2), the work to make them agree (§4), and six rulings R8 does not reach (§5).
Every behaviour quoted below was measured on 2026-10-01 against `unstable` at `f9a504b77`, with `l4` and `jl4-service` built from that commit; the probe files are in Appendix A.

**Related:** `TYPICALLY-DEFAULTS-SPEC.md` (the original design; its status header says what is built), `RUNTIME-INPUT-STATE-SPEC.md` (the four-cell `WithDefault` model; its header says superseded), `UNKNOWN-EVALUATION-SPEC.md` (drafted in parallel on `spec/unknown-evaluation`; three-valued evaluation), `doc/reference/types/TYPICALLY.md`.

---

## 1. The footgun

Meng, 2026-10-01: _"The different treatment of TYPICALLY in section given vs function given needs to be ironed out. This is a footgun."_

The same line of source means different things depending on where it sits:

```l4
§ `Rates`
    GIVEN rate IS A NUMBER TYPICALLY 3      -- omit it: the rule uses 3

GIVEN rate IS A NUMBER TYPICALLY 3          -- omit it: check error
      base IS A NUMBER
```

The split is wider than section versus rule.
It also runs between tools: `#EVAL` honours a section default that `l4 batch` and `jl4-service` refuse, the ladder presumes a rule default that `#EVAL` will not use, and Catala, docassemble and DMN each do something different again.

The props work package shipped on 2026-09-05 with R8 half-built, and its "Deferred" list (`IMPLICIT-PROPS-DESIGN.md:2411`) says so.
Its text there reads: _"`TYPICALLY` therefore has two behaviours today, not the one R8 asks for — but they are two, down from three."_
Measured across every tool, there are more than two.

### 1.1 What R8 already rules

From `PROPS-REDTEAM-2026-09-03.md` §2.5, agreed by Meng on 2026-09-04:

- A defaulted `GIVEN`, section or rule, may be omitted at a supply site, and the evaluator honours the default.
- The default is filled in once per evaluation, at the root; an inner `WITH` overrides it for that subtree.
- **Rule 1.** Positional sites omit nothing explicit; a rule's own defaulted `GIVEN` may be omitted only at a named (`WITH`) site.
- **Rule 2.** One declaration owns the default.
- **Rule 3.** A default is a module-scope expression, may name another binder or a definition, is evaluated lazily at the root, and a cycle is a check error. **Reversed 2026-10-12 by HAIRCUT (§4): a default is a literal.**
- **Surfaces.** The trace records a defaulted binder as its own event; the JSON schema lists a `TYPICALLY` parameter as optional, never in `required`, with its default and description.

D7.3 adds: a `MAYBE`-typed record field declared `TYPICALLY NOTHING` may be omitted at construction, and only then; the JSON boundary keeps defaulting an absent `MAYBE` field to `NOTHING` regardless.

---

## 2. Census: where `TYPICALLY` is honoured today

Rows are where the `TYPICALLY` is written; columns are what reads it.
"Honoured" means an omitted value takes the default.

| written on                | `#EVAL` / `l4 run`                                       | `l4 batch`                             | `jl4-service`, absent or `null`             | `jl4-service`, `{}`                            | ladder              | query plan |
| ------------------------- | -------------------------------------------------------- | -------------------------------------- | ------------------------------------------- | ---------------------------------------------- | ------------------- | ---------- |
| section `GIVEN`           | **honoured** (p1: `6`; `WITH … IS 5`: `10`)              | refused: "Missing required field" (p7) | refused: "missing required parameter" (p15) | **check error in the generated wrapper** (p15) | presumed, tentative | soft prior |
| rule `GIVEN`, by name     | refused: "you have not supplied these inputs: rate" (p2) | refused (p8)                           | refused (p14)                               | **FALSE, status success** (p14)                | presumed, tentative | soft prior |
| rule `GIVEN`, by position | arity error (p3) — correct under R8 rule 1               | —                                      | —                                           | —                                              | —                   | —          |
| `DECLARE` field           | refused at construction (p4)                             | —                                      | —                                           | —                                              | —                   | —          |
| `ASSUME` (deprecated)     | **ignored**: the result is the bare name (p6)            | —                                      | —                                           | —                                              | —                   | —          |

And independently of the row:

- **Only literals are accepted** (p5): `TYPICALLY phi` is "must be a literal". R8 rule 3 is withdrawn (HAIRCUT, ruled 2026-10-12, §4).
- **An enum constructor is refused on a `DECLARE` field and accepted on a `GIVEN`.** `colour IS A Colour TYPICALLY Red` checks on a rule `GIVEN` (p12) and a section `GIVEN` (p13), and on a record field fails twice: "must be a literal" and "I could not find a definition for the identifier Red" (p10). The second error is the real one: the field's default is checked where the enum's constructors are not in scope. The first is misleading, because `isTypicallyLiteral` (`TypeCheck.hs:1737`) accepts a nullary constructor and the message itself names nullary constructors as allowed.
- **The service's published schema carries no default.** **Fixed by W2** (#539): p15's `has capacity` is out of `required` and carries `"default": true` (§4.1). Before: it listed both probes' defaulted inputs under `required` with no `default` key (p14, p15). `L4.FunctionSchema` does attach one (`FunctionSchema.hs:255`, `:280`, `:291`), but the service builds its schema through `paramToParameter` (`jl4-service/src/Compiler.hs:509-518`), which ignores the `paramDefault` its `ExportedParam` carries (`Export.hs:72`). So `TYPICALLY.md`'s statement that the published list of facts carries the JSON Schema `default` keyword holds in `jl4-core` and not over the wire.
- **Exporters disagree.** Catala lowers a default to a caller-overridable `context` variable (`Catala/Lower.hs:1295-1296`, R10 of `CATALA-EXPORT-SPEC.md`). Docassemble pre-fills the question with it (`Docassemble/IR.hs:130`, `default:`), so the user still answers. OpenFisca replaces the default with its own: `GIVEN status IS A Status TYPICALLY married` exports as `default_value = Status.single`, the first enum member, exit 0, no note (`OpenFisca/Emit.hs:95`, `OpenFisca/Lower.hs:735`). Blawx lowers through `Relational/Lower.hs`, whose `R-TYPICALLY` fidelity note (`:2843-2855`) covers `ASSUME` only, and `BLAWX-EXPORT-SPEC.md` §5.1 rules Blawx's default "dropped, disclosed". For `GIVEN rate … TYPICALLY 3`, the DMN fidelity report, OpenFisca (which has no fidelity report) and Blawx all drop the default without a word. dmn-md, bpmn and yscript were not surveyed.
  W9 surveyed all eight formats on 2026-10-02 (table under T5 below) and found three more silent cases: dmn-md and bpmn dropped a default like DMN, yscript compiled a module whose exported rule read an `ASSUME … TYPICALLY` and dropped the default, and Catala dropped the default of a section `GIVEN`, an `ASSUME` and a record field.
- **The ladder presumes a rule default the evaluator will not use.** `ladder-core` lifts each atom's wire `typically` into `ViewSpec.defaults` (`ts-shared/ladder-core/src/viz-adapter.ts:212-222`) and lays it under the user's answers, with `respectDefaults` true unless the caller says otherwise (`layout.ts:412`). For a rule `GIVEN` that is an answer `#EVAL` cannot produce.

### 2.1 How much source this touches

Counted 2026-10-01 by a heuristic that classifies each `TYPICALLY` by its enclosing declaration, skipping comments:

| tree                                    | section `GIVEN` | rule `GIVEN`  | `DECLARE` field | `ASSUME`     |
| --------------------------------------- | --------------- | ------------- | --------------- | ------------ |
| `jl4/examples` (incl. the canon mirror) | 13 in 11 files  | 14 in 6 files | 18 in 6 files   | 3 in 2 files |
| `doc/`                                  | 3 in 2 files    | 2 in 1 file   | 3 in 1 file     | 0            |
| `jl4-core/libraries`                    | 0               | 0             | 0               | 0            |
| `legalese/canon` (its own checkout)     | 0               | 0             | 4 in 2 files    | 0            |
| `pc-encode/deposit` (SG Penal Code)     | 0               | 0             | 0               | 0            |

Making an omitted default work is additive everywhere except `ASSUME`: today every omission is an error, so no file that checks today changes its answer.
The `ASSUME` sites are `ok/typically-basic.l4:32-33` and `ok/assume-heads-and-roles.l4:42`.

---

## 3. Sorted: loud and silent

Readers ration attention, so the silent failures come first (user `CLAUDE.md` rule 7).

**Silent — a wrong answer with exit 0:**

- **S1. The service turns "uncertain", and with it every missing boolean, into FALSE.** `{}` is the wire format's uncertain value (`FnUncertain`, `Backend/Api.hs:74`). One `{}` on any input forces the whole request onto the wrapper path (`Backend/Jl4.hs:527-535`, `:564`), whose code generator binds every boolean as `fromMaybe FALSE` (`Backend/CodeGen.hs:239`, `:335`, `:603`), so on that path an absent or `null` boolean is FALSE as well. Probe p31: `` eligible MEANS `is resident` AND NOT `has criminal record` ``, with `has criminal record` absent and an unused input sent as `{}`, returns `true` with no diagnostic: a missing criminal record reads as none. Deontic functions always take the wrapper path. On p14, `has capacity: {}` returns `{"result":{"value":false}}` with no diagnostic, although the input is declared `TYPICALLY TRUE`; `is adult: {}` does the same. This is the case an investigating officer hits when a fact is unsettled: "uncertain" comes back as "no".
  **Fixed by W1** (#530, smucclaw/l4-ide#992): p31 now stops with "I needed to know the value of `has criminal record (not supplied)`", and p14's `{}` stops naming `has capacity (not supplied)`.
- **S2. The `ASSUME` deprecation advice changes the answer, and says it does not.** The warning on p6 says "Nothing is broken: the file still checks, runs and exports as before" and recommends a section `GIVEN`, and `doc/reference/errors/README.md:571` calls that rewrite "safe to take". `doc/reference/types/TYPICALLY.md:150-155` says the opposite, correctly. On an `ASSUME` with a `TYPICALLY`, that move switches the default on: p6 evaluates to the bare name, and the same declaration as a section `GIVEN` (p7) evaluates to `TRUE`.
  **The pages say so now:** the `ASSUME` entry of `doc/reference/errors/README.md` no longer calls the rewrite "safe to take" and says it is not always a respelling, and so do `doc/reference/types/ASSUME.md` and the `ASSUME` section of `doc/reference/types/TYPICALLY.md`.
  The warning said so too, from legalese/l4-ide#952 (decided by Claude 2026-12-04, pending Meng's review): when the suggested line carried a `TYPICALLY`, the message added a paragraph that moving it can change an answer.
  Since 2026-12-26 the suggested line leaves the `TYPICALLY` off, which keeps the answer, and the paragraph says that the `ASSUME` carries a default, that `TYPICALLY` is deprecated, and where to read how a fact takes a value (decided by Claude 2026-12-26, pending Meng's review).
  Its sentence "Nothing is broken: the file still checks, runs and exports as before" stays, and is about the file as written.
  With W9 as re-built, that is not true of every export: yscript refuses an exported rule that reads an `ASSUME` carrying a `TYPICALLY` (T5b), and DMN refuses a model that would name an imported `ASSUME` (N550); the glossary, the errors page and `TYPICALLY.md` say so, and the warning's text does not (pending Meng's review).
- **S3. Canon keeps each default twice, and nothing checks the two agree.** Because a field default does nothing, encoders restate it as a named constant that call sites pass. In `legalese/canon`, `subjects/sg/succession/encodings/legalese/sg-succession-domain.l4:188-200` declares `TYPICALLY TRUE` on two `Interpretation` fields and then builds `the orthodox reading` with both set by hand. `subjects/sg/child-support/encodings/legalese/sg-child-support-domain.l4:91-106` does the same with `the live reading`, and says why: _"It restates the TYPICALLY defaults so that call sites and #ASSERTs have a value to pass; the defaults above remain the normative statement of the readings."_ Edit one and the encoding silently runs on the other. `subjects/us/regcf/encodings/cleanroom-2026-08/regcf-denovo.l4:134-140` gave up on the field default altogether, because of the enum defect in §2. _Note 2026-12-02: `sg-child-support-domain.l4`, cited above, left l4-ide's mirror that day; it is at `legalese/commons@ba32c99b8`, `subjects/sg/child-support/encodings/legalese/sg-child-support-domain.l4`, byte-identical to the mirror's copy at pin `2ae4fee7d`.
  The succession half, also 2026-12-02: at the pin of that day, the two `TYPICALLY TRUE` defaults that `sg-succession-domain.l4:188-200` is cited for are comments (`:201-202`, kept "so no answer changes", `:203-205`), `the orthodox reading` that sets both fields by hand is at `:210`, and the cited range sits about eight lines lower; the sentence "declares `TYPICALLY TRUE` on two `Interpretation` fields" no longer holds there, and nobody has run the old defaults against the new ones (`CANON-REGRESSION-CORPUS-SPEC.md` §4.4)._
  **Made avoidable by W5, not closed** (§4.2): a construction may leave a defaulted field out (`ok/typically-record-construction.l4`), so a restated constant is no longer needed to override one field.
  S3's own defect, that nothing checks the two agree, is the check-time warning that §4.2 lists as not built; removing the restated constants is a change to canon, not to this repository.
- **S4. The ladder shows an answer the evaluator cannot give** (§2, last bullet). It is drawn as tentative, which is honest about provenance, but no evaluator path reproduces it.
  **Closed by W4** (§4.2): `#EVAL` of the rule with the other inputs by name takes the default the ladder presumed (`ok/typically-named-site.l4`), so there is a path that reproduces it.
- **S5. The service's wrapper path never delivered a section `GIVEN`'s value** (found while building W1, fixed by it in #530). It bound the name with a `LET` around the call, which does not reach the rules that read a section `GIVEN`: they saw its `TYPICALLY` default, or an assumed term. L6 hid this whenever the request had a boolean. Without it, `has capacity: false` (declared `TYPICALLY TRUE`) with a `{}` on an unread input answered `true`. W1 supplies section `GIVEN`s with `WITH`, the language's way of supplying them at a root.

**Loud — the tool refuses:**

- **L1.** A rule's own defaulted `GIVEN` cannot be omitted at a named site (p2).
  **Fixed by W4** (§4.2): p2's `#EVAL scaled WITH base IS 10` is `30` (`ok/typically-named-site.l4` asserts it).
- **L2.** `l4 batch` and the service refuse an omitted section default that `#EVAL` honours (p7, p15).
  **Fixed by W3** (#539): both fill it, and list it in `presumed` (§4.1).
- **L3.** A defaulted record field cannot be omitted at construction (p4).
  **Fixed by W5** (§4.2): a defaulted field left out of a construction takes its default (`ok/typically-record-construction.l4`).
- **L4.** An enum default on a record field fails with a misleading message (p10).
  **Fixed in #539** (the checking half of W5, which W3 needs, §4.1): p10 checks clean, and a record built from it evaluates (`DECIDE p IS Paint Red 2`, then `#EVAL p's colour`, gives `Red`).
- **L5.** An expression default is refused (p5).
  Since HAIRCUT (2026-10-12, §4) that is the ruled behaviour, not a limit.
- **L6.** For a section `GIVEN` boolean sent as `{}`, the generated wrapper calls `fromMaybe` without importing the prelude, and the request fails with "could not find a definition for the identifier fromMaybe" (p15). It is not the obvious cause: `hasBooleans` counts booleans among both the rule's own and the section's inputs (`CodeGen.hs:131-133`), so the `IMPORT prelude` line is emitted.
  **Cause traced 2026-10-01:** the wrapper is appended after the source, so it lands inside the source's last `§` section, and an `IMPORT` inside a section does not resolve (`§` heading, then `IMPORT prelude`, then `fromMaybe` fails the same way in a plain `l4 run`).
  W1 removes the import, so the failure is gone; an `IMPORT` silently not resolving after a heading is a language question this spec does not take up.
- **L7. On the wrapper path a genuine `ASSUME` is still not delivered** (found while building W1; open). `ASSUME age IS A NUMBER` with `age: 30` and a `{}` elsewhere stops with "I needed to know the value of age". `WITH` cannot supply an `ASSUME`, so this needs the module-level rewrite the direct path uses (`rewriteModuleAssumes`); it bears on W6.

Every loud item is a place where a user learns the rule.
The silent ones are why this is a footgun.

---

## 4. The resolution

**One behaviour, stated once.**
`TYPICALLY d` on a name means: when nothing supplies this name at the point where a value must come from outside, use `d`.
That holds wherever the name is declared and whichever tool evaluates it.
A supplied value always wins, and "I don't know" is not an omission (§5, T3).
A tool that cannot honour the default says so; none may quietly substitute something else.

The work items, ordered silent-first.
Each is independently landable unless it names a dependency.

| #   | item                                                                                                                                                                                                                                                                                                                                                                                                                                                     | closes       | where                                                                                                                                                                |
| --- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| W1  | The service stops making `{}` and `null` FALSE. Under T3 both become an assumed term for a non-`MAYBE` input: stuck if the rule needs it, harmless if it short-circuits away. Under `UNKNOWN-EVALUATION-SPEC.md` they later become Unknown.                                                                                                                                                                                                              | S1, L6, S5   | **Built in #530.** `Backend/CodeGen.hs` (placeholder assumed terms; section `GIVEN`s by `WITH`); `Backend/Jl4.hs` `splitAssumeParams`                                |
| W2  | The service's schema carries `default` and leaves a defaulted input out of `required`.                                                                                                                                                                                                                                                                                                                                                                   | R8 surface   | **Built in #539** (§4.1). `Compiler.hs` `parametersFromExport`; `L4.Export.isRequiredInput`, `honouredDefault`                                                       |
| W3  | `l4 batch` and the service fill an absent defaulted input with its default, at the root. In `l4 batch` this covers JSON, YAML and CSV input, and an empty CSV cell is absent (T3c).                                                                                                                                                                                                                                                                      | L2           | **Built in #539** (§4.1). `L4/Cli/Batch.hs`; `Backend/Jl4.hs` root fills; the JSON decoder in `Machine.hs`                                                           |
| W4  | A rule's own defaulted `GIVEN` may be omitted at a named site. R8's other half: thread the callee's `FunTypeSig` defaults to `supplyAppNamed` (`IMPLICIT-PROPS-DESIGN.md:2441`). Positional sites stay as they are (R8 rule 1).                                                                                                                                                                                                                          | L1, S4       | **Built 2026-11-17** (§4.2): `TypeCheck.hs` `supplyAppNamed`, `functionInputDefaults`                                                                                |
| W5  | Record fields: a defaulted field may be omitted at construction (D7.3, widened by T1); fix the field-default scoping defect and its message.                                                                                                                                                                                                                                                                                                             | L3, L4, S3   | **Built 2026-11-17** (§4.2): `TypeCheck.hs` `supplyAppNamed`, `withCheckedFieldDefaults`                                                                             |
| W6  | `ASSUME … TYPICALLY` per T2. **Deferred, not built.** The maintainer, 2026-10-02: _"I'd be ok with skipping or deferring W6 as ASSUME is being deprecated."_ (source: legalese/l4-ide#551.) T2 stays ruled; `ASSUME … TYPICALLY` is still ignored by `#EVAL` and stays in `required`, and S2 stays open.                                                                                                                                                 | S2           | `Discharge.hs` `fillInDefault` (`:281-295`), the deprecation message                                                                                                 |
| W7  | Expression defaults with the cycle check (R8 rule 3). **Withdrawn** by HAIRCUT (ruled 2026-10-12): a default is a literal, so there is no cycle to check.                                                                                                                                                                                                                                                                                                | L5           | `TypeCheck.hs:1724-1745`; `FunctionSchema.typicallyToJson` must then carry source text                                                                               |
| W8  | The trace records "took its default", with the declaration line (R8 surface).                                                                                                                                                                                                                                                                                                                                                                            | —            | **Carried from #552** (§4.4), not merged: the event (W2+W3, §4.1) is rendered in the text trace, the service's reasoning tree and the graph. `L4.EvaluateLazy.Trace` |
| W9  | Every exporter either maps the default to the target's own mechanism or emits a fidelity note (T5). **Built on `feat/typically-w9r`, not merged** (table under T5).                                                                                                                                                                                                                                                                                      | §2 exporters | `Dmn/`, `OpenFisca/`, `Blawx/` lowerings                                                                                                                             |
| W10 | Documentation and stale records: `doc/reference/types/TYPICALLY.md` (one behaviour; delete the "everywhere else: metadata only" half), `typically-example.l4`, the header comment of `ok/typically-basic.l4`, the status headers of `TYPICALLY-DEFAULTS-SPEC.md` and `RUNTIME-INPUT-STATE-SPEC.md`, the deferred list in `IMPLICIT-PROPS-DESIGN.md:2411`. Canon's restated constants (S3) can go once W5 lands; that is a canon change, not this repo's. | —            | —                                                                                                                                                                    |
| W11 | A plain `#EVAL` or `#ASSERT` names each default it took, with its value, in a `NOTE:` line after its answer (R8: "every directive and trace output names each parameter that took its default").                                                                                                                                                                                                                                                         | —            | **Carried from #552** (§4.4), not merged. `L4.EvaluateLazy.defaultNotes`; `l4 run`'s `Notes:` and JSON `notes`; the editor, the REPL, the WASM API                   |

**RULED 2026-10-12 (HAIRCUT, in chat).**
`TYPICALLY` takes only a literal: a number, a string, or a nullary constructor (an enum value such as `Green`, and `TRUE`, `FALSE`, `NOTHING`), which is `isTypicallyLiteral` (`TypeCheck.hs`) as it stands.
It reverses R8 rule 3, "a default is a module-scope expression, may name another binder or a definition" (`IMPLICIT-PROPS-DESIGN.md` §11.5), and W7, expression defaults (legalese/l4-ide#557), does not land.
The fallback a default used to compute is written as an input `MAYBE … TYPICALLY NOTHING` plus an ordinary `CONSIDER … WHEN JUST d THEN d OTHERWISE <expr>`.
The maintainer's words, verbatim, 2026-10-12 in chat: _"if we radically simplified TYPICALLY to prohibit complex expressions and only allowed simple values we increase simplicity without making the desired ideas impossible to express; the programmer just has to find other existing ways of saying the same thing, no?"_ and _"It just feels like we're asking the TYPICALLY keyword to do the job of an OTHERWISE branch."_
(Source: legalese/l4-ide#551, in the spec as its branch carries it.)
Lane C cards L1 to L6 become moot, and L1 is the ruling's card (as #551's spec recorded it; the card store was not read).

### 4.1 W2 and W3, as built (2026-10-02)

Built in #539 on top of #530 (W1).
Everything below was measured on the branch's own `l4` and `jl4-service`; the CLI tests in `jl4/tests-cli/Main.hs` ("l4 batch: TYPICALLY defaults (W3)") and the service tests in `jl4-service/test/IntegrationSpec.hs` ("TYPICALLY defaults (W2, W3 …)") pin it.

**One mechanism for every fill site: the event is raised where the default is forced.**
T6 lists only defaults "actually forced", so the fill sites do not raise the event themselves; they mark the place the default lives, and the evaluator raises W8's event the first time that place is forced (`L4.EvaluateLazy.Machine.Presumed`, `notePresumedForce`, called from `evalRef`).
There are three such places:

- a section binder's default, which discharge already turns into a 0-ary definition (`Discharge.hs` `fillInDefault`); `evalDecide` registers it;
- a record field the JSON decoder filled from its `DECLARE` (`jsonValueToWHNFTyped`); the decoder registers it;
- a default the service's direct path filled at the root, which it adds to the module as a 0-ary definition (`Backend/Jl4.hs` `RootFill`) and hands to the evaluator (`execEvalExprInContextOfModuleWith`'s `RootFills`).

So T6b's "every other fill site emits W8's event itself" is met in substance, with one deviation of form: the fill site marks, and the force reports.
The alternative, reporting at the fill site, lists a default the rule never read, which T6 rules out; measured, `is adult` FALSE leaves `has capacity` unread and `presumed` empty, on every path.
Each event carries the path it landed at, the `SrcRange` of the `TYPICALLY` that supplied it, and which fill site made it (`PresumedOrigin`), and is reported once per directive (`EvalDirectiveResult.presumed`).

**Where each tool fills.**

- `l4 batch` decodes each row into a generated `InputArgs` record with one field per input, so a defaulted input is a field carrying its `TYPICALLY`, and the decoder fills it: one fill site for rule `GIVEN`s, section `GIVEN`s and record fields alike, and it survives the re-print (R6), because the wrapper is source text.
  A section binder is therefore filled by the decoder in batch, not by discharge (batch drops the binder's `ASSUME` and rebinds it from the row, as before).
- The service's direct path fills a rule `GIVEN` and a record field by root fill, and leaves a section `GIVEN` absent so that discharge fills it (T6b).
- The service's wrapper path declares a defaulted rule `GIVEN` as an `InputArgs` field of its own type carrying the `TYPICALLY` (not lifted to `MAYBE`), and leaves a defaulted section `GIVEN` out of its `WITH`, for discharge.
  It also sends `null` for every input the request left out that is not being defaulted, because on that path absent and `null` were always the same (W1) and the hard switch below would otherwise refuse the wrapper's own lifted `MAYBE`s.
  The exception is an input the author declared `MAYBE`: it stays absent, so that the decoder fills its `NOTHING` and reports it under soft, and refuses it under hard (T1b), as the direct path does.

**T1b's decoder half.** All three decoders read a field's default from its `DECLARE`: the `Machine.hs` decoder from the evaluated module's records and, through `GetLazyEvaluationDependencies`, its transitive imports' (`execEvalModuleWithEnvAndImports`); the service's direct path from `compiledAllDeclares`; the wrapper through the first.
A declared default wins over D7.3's `MAYBE` fallback, and with presumption off neither fires.
A field left out that nothing fills is refused with every such field of the object named in one message ("Missing required fields 'a', 'b' in JSON object"; one field keeps the old wording); the direct path names every failing input, one per line.
`FunctionSchema.hs` and `JsonSchema.hs` drop a field with a `TYPICALLY` from `required`.
Not covered here: a field of an enum constructor that carries data was listed as required (and its default printed) and no decoder fills it, because none decodes such a constructor from JSON; the schema stops listing a defaulted payload field as required since L7 (§4.2, "Payload fields"). A record built inside L4 is W4/W5 (§4.2).

**T3, and null kept apart from absent from the wire inward.** On the service, `"x": null` arrives as a key present with no value and an absent key as no key (`Backend/Api.hs` `FnArguments`); the direct path reads the three cells from the request map before anything collapses them (`Backend/Jl4.hs` `suppliedIn`, `Supplied`), and the wrapper path fills only keys that are absent (`wrapperPlan`). Tests send `null` and absent on both paths ("keeps null apart from absent on the wrapper path", "never takes a default for null").
`null` on any input or field that is not a `MAYBE` is refused, naming it, whether or not it has a default ("Field 'x' is null, which means the value is not known: supply a value"; with a default, "…, and that never takes the TYPICALLY default: supply a value, or leave it out to use the default" under soft, and under hard "…: supply a value (leaving it out is refused too, because presumption is hard)", since under hard an input left out is refused and so is no way out; 2026-11-18, `RefuseNull` carries a `NullDefault` and the hint follows the mode); `{}` likewise, being `null` (T3), and the message spells it as sent.
Whether a field is a `MAYBE` is decided on its type with synonyms expanded, so a synonym for `MAYBE` keeps D7.3's fallback (`jsonValueToWHNFTyped` via `expandTypeSynonyms`; the direct path via `miSynonyms`).
Following T3 (review: the report's item 5): an enum input with no default sent as `null` used to decode to `NOTHING`, so the case answered with status success.
The decoder now names the field in every primitive mismatch (`Expected JSON boolean for field 'x' but got: Null`), where it used to name only the JSON kind.

**T3c.** An empty CSV cell is dropped from the row (`Batch.hs` `parseBatchInput`), so it is absent exactly as a missing column is.
Batch reads CSV with its own row loop over cassava's `header` and `record` parsers (`csvRows`), because `Csv.decodeByName` drops every record that parses to one empty field, and a line holding only `""` parses to that as a blank line does: a one-column file lost that row, two rows in and one out, exit 0.
**RULED 2026-10-12.** Meng marked `accept`, option A on bench card R4 of "Main Wave Rulings" (<https://claude.ai/artifact/Lpj7TuD6CMHQ5v63yxSGnb>) at 23:54:41Z, with no note.
The ruling, as printed on the card: in `l4 batch` CSV a blank cell is absent whether it is empty, spaces only or a quoted `""`.
Conditions: FLOTILLA 14 takes unstable's CSV row reader (`csvRows`), so `main` and unstable agree on one-column files, with Scalpel saying whether the ragged-record refusal and BOM handling come with it; `doc/tutorials/getting-started/l4-cli.md` gains one sentence: to pass an empty or all-space text, use JSON or YAML.
Still assumed, not ruled: an unquoted blank line is not a row.
The two shapes after this paragraph, a short or long record and a line of spaces, are under "Decided by Claude overnight" below.
A leading UTF-8 byte-order mark is not part of the header (review B1): Excel's "CSV UTF-8" export writes one, and it renamed the first column, so that input took its default on every row.
Its `MAYBE` paragraph measured both ways: an empty cell for `GIVEN premium IS A MAYBE NUMBER` gives `NOTHING` under soft and "Missing required field 'premium'" under hard.

**T4, and the names chosen for it** (assumptions, not rulings; Meng's soft and hard of T3c):

- `l4 batch --presumption soft|hard`, default `soft`.
- The service: `"presumption": "soft" | "hard"` in the request body, beside `arguments`, and on the batch endpoint's body for all its cases; absent means `soft`.
- In the core: `EvalConfig.presumeDefaults`, read by discharge (`dischargeModuleWith`) and by the decoder.
- T4b: the switch reaches only the request's decode, following the ruling (review code #1, silent M3).
  The decoder treats a decode at `EvalConfig.requestRecord` (`L4.Presumption.requestRecordName`, set by batch and the service wrapper) as the request's, through `DecodeAt.isRequest`, and its nested fields inherit that.
  A decode the rules make of their own fills its defaults in both modes and lists them in `presumed` in both, as `JSONDECODE <type>: <field>`, which is T4b's "rests on presumed x" (`L4.EvaluateLazy.requestPresumed`).
  It was listed under hard only until the O1 ruling of 2026-10-11 (condition 3, DECODERRING); `jl4/tests-cli/Main.hs` pins both modes.
  Before this, hard mode withdrew a rule's own decode's defaults too, and the failure escaped the `EITHER`, so the rule's own `WHEN LEFT` never ran.
  `#EVAL`, which no request reaches, takes `presumeDefaults` as on.

**T6, and the shape chosen for `presumed`** (assumptions):

- A list of strings: an input's name, or the path to a field below it, dot-joined, with a list element as its index (`people[0].age`).
- `l4 batch`: a top-level `presumed` array on every evaluated row, in every format, an error row included (whatever was forced before it stopped, so the envelope keeps one shape). With `--format csv` a `presumed` column holding the same list as compact JSON, `[]` when empty: a name may contain `,` or `;` (`` `of sound mind; sober` `` checks), so no separator could be read back. A `--validate-only` row evaluates nothing and has none. Assumed, not ruled.
- The service: `presumed` beside `result` on every answer, always present; `@presumed` on each case of the batch endpoint. A refusal is an answer, so `EvaluatorRefused` carries its own `presumed` beside the reason, and a refused case of the batch endpoint carries `@refused` and `@presumed` (review M5). Any other error body has none, since nothing was answered; an errored case of the batch endpoint carries `@error` instead of vanishing into `casesIgnored` (review m5). The MCP tools take no `presumption` and evaluate soft; their result is the same JSON, `presumed` included. Assumed, not ruled. (U3, ruled 2026-11-17, replaces this with a reserved `presumption` argument; it is not built on this branch, see §4.2.)
- Only events belonging to the request count (T6b): a section binder's, a root fill's, or one from the request's decode (origin `FromRequest`), and only for an input the function takes. A `JSONDECODE` the rules make of their own is not the request's (this is the first build's reading: since the O1 ruling of 2026-10-11 it is listed too, in both modes, §4.1). One function decides this for both tools (`requestPresumed`), and the origin is set where the decode starts, not by comparing printed type names (review code #6).
- **D7.3's `NOTHING` for a left-out `MAYBE` with no `TYPICALLY` is listed**, like a default. T1b puts that fallback under the presumption switch, so it is a presumption, and leaving it out would let a soft run and a hard run differ with `presumed` saying nothing. _Decided by Claude overnight 2026-10-02, pending Meng's review._ Its event carries no declaration range, since no `TYPICALLY` supplied it. A `null` on a `MAYBE` is a value and is not listed.
- **A section default counts as forced on the first READ of its value, not when discharge binds it at the root.** A default that is declared, left out and never read does not appear. _Decided by Claude overnight 2026-10-02, pending Meng's review._ This is the likeliest silent over-report, so it is tested as `FALSE AND <defaulted input>` on batch and on both service paths ("lists only a default the evaluation actually read", "lists a section default only when the rule reads it, on both paths").

**Other open shapes, assumed, not ruled:**

- `{}` as a value: see "Decided by Claude overnight" below.
- Presumption off makes a defaulted input behave exactly like an absent input with no default in the same tool: batch refuses it naming it, the direct path refuses it naming it, the wrapper path treats it as not supplied, exactly as W1 left that path. Never a third behaviour; the messages only add why the default was not used.
  So in batch and on the direct path the refusal is eager: a left-out defaulted input the rule would never have read is refused too (`{"is adult": false}` under hard names `has capacity`), as an input with no default always was. The batch page says so.
- `ASSUME … TYPICALLY` stays in `required` until W6, and is neither published nor filled.

**W2.** `isRequiredInput` (`L4.Export`): with presumption on, an input is required unless it is a `MAYBE` or has a default a request may omit.
`honouredDefault` withholds a written `ASSUME`'s `TYPICALLY`: `#EVAL` does not honour it (W6), so neither the schema nor either tool does yet, which keeps R1's parity for it.
`typicallyToJson` now publishes an enum default as its constructor's name and `NOTHING` as `null`.

**The checking half of W5** (p10), which batch needs, because its `InputArgs` carries an input's `TYPICALLY` verbatim.
Phase 1 checked a `DECLARE` while only type names were in scope, so `colour IS A Colour TYPICALLY Red` could not resolve `Red`; a field's default is now checked in phase 4 (`TypeCheck.hs` `checkFieldDefaults`).
Omitting a defaulted field at a construction (L3) is W5 (§4.2).

**R1, parity with `#EVAL`.** Holds for section `GIVEN` defaults: batch, the service and `#EVAL` give the same answer with the binder omitted (`jl4/tests-cli/fixtures/batch-typically-section.l4`: ``#EVAL `can contract` TRUE`` is `TRUE`, and so is the batch row `{"is adult": true}`).
It holds for a rule `GIVEN` and a record field too since W4 and W5 (§4.2): `#EVAL` took those omissions as an error (p2, p4) before, while batch and the service filled them at the root, as W3 rules.
**That gap was accepted while it lasted, and the batch documentation page (`doc/tutorials/getting-started/l4-cli.md`) said so; it says now that a call inside the file may leave out the same things.** _Decided by Claude overnight 2026-10-02, pending review._

**Not fixed, and outside W3: a section input overridden by an inner `WITH` does not run under `l4 batch`.**
`outer MEANS inner PLUS (inner WITH r IS 100)`, with `r` a section `GIVEN`, gives `206` and, `WITH r IS 5`, `210` under `#EVAL`, and under `l4 batch` fails to type-check with every input supplied: "You are giving named inputs to inner … but it is not a function, so it takes none."
Batch drops each read binder's `ASSUME` and redefines it as a plain value bound from the row (`Batch.hs` `unbindRead`, `rewriteModuleAssumes`), so the binder a `WITH` names no longer exists.
It fails the same way on the 2026-09-28 `l4`, so it predates #539.
The likely fix is the service wrapper's: keep the binder and supply it at the root with `WITH`, leaving a defaulted one to discharge as T6b says. For batch that would probably also mean renaming the `InputArgs` fields, which share the inputs' names (the service suffixes them ` (input)`), and so changing the "Missing required field" messages batch prints. It is not done here, and the batch page states the limit.

**Also fixed on the way.** Batch's `InputArgs` printed one field per line with a leading `, `, and a field after one whose type is an application (`MAYBE NUMBER`) failed to parse ("incorrect indentation"), so an export with a `MAYBE` input before another input failed every row; it now prints the fields without separators.
The service wrapper had the same layout, and under hard it failed to compile a module soft ran (review m4, code #13); `generateInputRecordLifted` now prints the same way.
legalese/l4-ide#531 cured the same symptom from the other end, by lifting the printer's `MAYBE OF X` to `MAYBE X`; the two fixes are independent, and both are in.
On the wrapper path a missing `DATE`, `TIME` or `DATETIME` with no default still fails as "Evaluation produced unknown value", naming nothing: `wrapperPlan` keeps W1's lifting for them, because the wrapper converts them from strings (since #532 all three, as `MAYBE STRING`). Measured on the rebased service, 2026-10-02; the README lists it.

**Review fixes (2026-10-02).** After the code-quality and silent-failure reviews, beyond those recorded above:

- One fill decision (review code #4): `L4.Presumption.fillDecision` decides absent / `null` / value against default / `MAYBE` / neither and soft / hard, and supplies the words; the decoder, the direct path's root and nested fills, and their messages all use it. The mechanisms stay separate, because they differ (a decoder, AST root fills, discharge). The direct path's nested refusal now names the field's path.
- One wrapper plan (review code #5): `Backend.Jl4.wrapperPlan` decides each input's field for all three wrapper builders (plain, deontic, and the `createFunction` slow path). On it, a defaulted non-`BOOLEAN` input sent as `null` keeps its own type, so the decoder refuses it by name (review m8); it used to fail as "Evaluation produced unknown value". The slow path has no test of its own: it runs only when `precompileModule` fails and `typecheckModule` then succeeds, which no test fixture reaches.
- Wrapper messages drop the wrapper's own ` (input)` suffix (review m6), and a section `GIVEN` is a `Parameter` in the direct path's messages, not an `ASSUME` (review code nit 22).
- An exact default reaches the evaluator exactly (review m1): the printer writes a `NumericLit` from its `Rational` (`prettyRatioExact`), so `0.10000000000000000001` no longer goes through a `Double` in batch's re-print or the service wrapper.
- The schema publishes an enum default as the constructor's own name, unqualified (review m2), and the query plan's schema (`parametersFromDecideWithErrors`) now agrees with the service's on `required` and on a written `ASSUME`'s default (review code #7).
- The registry of defaults is per evaluation, keyed by address number in an `IntMap` and confirmed by the reference's own pointer, and `snapshotRef` re-registers the copy it makes (review code #2, #3). No cross-request leak: every request builds its own `EvalState`, and a concurrent test asserts each response's own `presumed`. Measured on `fib 30` with one section default never read, so the registry is non-empty throughout: 3.28 s before, 3.30 s after, 3.10 s on a 2026-09-28 `l4` without W3 (median of five, interleaved). So a module with any outstanding default pays about 6% on a force-heavy run, which this change did not reduce; marking the thunk instead, as the review suggests, is the way to remove it. A reader that peeks at a thunk without `evalRef` (`peekWHNF`, `peekNF`, `peekName`) does not report a default, and the peeks of the deontic machinery feed only the deontic log (`whenDeonticLog`, `Machine.hs:3326`, `:3381`) and the wording of a note (`:3453`).
  The answer does not read an event through them: the party match forces the event's party (`continueRef ev'party`, `Machine.hs:3398`), the equality forces its fields (`runBinOpEquals`, `:3401`), the action is matched through `continuePattern ev'act` (`:3412`), whose pattern cases push a frame and continue with the scrutinee reference (`matchPattern`, `:5321-5323`), and `nfAux` forces the party and action of the event that revealed a breach (`EvaluateLazy.hs:823`).
  So a default in an event's party or action is reported when the answer reads it (checked against those lines on 2026-11-18).
- Residue: the schema still lists an input typed by a synonym for `MAYBE` as `required` (`L4.Export.isMaybeType` does not expand synonyms, and an imported synonym is not visible there). That errs loud: a client following the schema sends the input.
- Not changed, and operational notes for the pull request: the redeploy compatibility gate ignores a changed default (review m3; U2, ruled 2026-11-17, makes a changed default a reported notice and not a rejection, see §4.2, and is not built on this branch), and every stored `bundle.cbor` is recompiled once after upgrade, logging "Corrupt bundle.cbor" (review code #11; the text is quoted in `EVERY-EACH-QUANTIFIER-SPEC.md`, so it is left as is).

**Decided by Claude overnight 2026-10-02, pending Meng's review.** Three shapes W3 had made quiet that were loud before it; the lead's rule was to restore the loudness exactly there. Each is in its own commit, so that it can be reverted alone, and each names the alternative.

- **An unknown key, where a default was filled (review M1).** Before W3, a misspelled key on a non-`MAYBE` input was loud, because the input it misspelled was then missing; once that input has a default, ignoring the key let the misspelling take the default, with status success and only `presumed` to show it. So in any object where a default was filled (the request's top level, a record inside it, a CSV row, which takes its keys from the header), a key that matches nothing is refused, naming it and the nearest declared name (`Unknown field 'has capasity' (did you mean 'has capacity'?)`; on the service's top level, `Unknown parameter …`). Postel's law still holds in an object where no default was filled, so nothing that worked before W3 starts failing. "Filled a default" means a `TYPICALLY`; D7.3's `NOTHING` for a left-out `MAYBE` does not count, because it predates W3, and counting it would break requests that worked. The decoder applies it to every decode, a rule's own `JSONDECODE` included, since there too the object would have failed before W3; the service checks its top level once for every path (`refuseUnknownArguments`), and `--validate-only` agrees, records and lists included (`validateRow`, `unknownIn`). Consequence to weigh: a CSV with a column that is not an input, such as an `id` kept for joining output to input, now fails on every row that takes a default. _Alternative:_ no refusal; an `unrecognised` list beside `presumed`, with `presumed` declared in the per-deployment OpenAPI so that a generated client keeps both.
- **An unknown name anywhere at the top level: hard refuses it, soft warns of it (legalese/l4-ide#1390).**
  Assumed, not ruled (GM, for Meng, 2026-12-26; decided by Claude, pending Meng's review).
  M1's refusal stood only where a default was filled, so a case that still sent an input the rule had dropped, or misspelt a `MAYBE` input, was answered without it and nothing said so.
  What is built, for a name at the top level of a case or request that matches no input of the rule (an input is a `GIVEN` of the rule or a section `GIVEN` or `ASSUME` it reads; in the service it is also any other name the function's published schema lists):
  - With presumption hard, the case is refused, naming the name and, when one is close, the nearest input: `Unknown field 'factro' (did you mean 'factor'?). Presumption is hard, so a name that matches no input is refused rather than ignored`.
    `l4 batch` refuses before it evaluates, with the unknown names and then the inputs the row leaves out and nothing else `--validate-only` says (its type checks disagree with the run for a `{}` on a `MAYBE`), so a misspelt `MAYBE` input is named together with the input it left out (`Missing required field: 'factor'`).
    The service refuses before its direct and its wrapper paths part, and in the slow path that repeats the check (`refuseUnknownArguments`).
  - With presumption soft, where nothing takes a default, the answer is what it was, and the name is warned of in the same words, with the reason clause `A name that matches no input is ignored, and the answer does not use it. Presumption hard refuses such a name`.
    `l4 batch` prints one line on stderr for each distinct name, at the end of the run, with the number of rows that sent it and the first, so a CSV with a label column such as `id` gives one line and not one for every row; nothing enters stdout, so every output format is byte for byte what it was.
    `--validate-only` reports the same way and the row stays valid; under hard the row is invalid.
    For a CSV file `l4 batch` calls the name a column, in the hard refusal, in `--validate-only` and in the warning; a JSON or YAML file's names are fields, review M1's refusal keeps `field`, and the service says `parameter`.
    The service's answered response has a new optional list `warnings`, one entry for each name, left out of the JSON when empty so that every response without one is what it was; the batch endpoint carries the same entries for an answered case as `@warnings`, beside `@presumed`, left out when empty.
    A refusal (`EvaluatorRefused`) or an error does not carry them (decided by Claude 2026-12-26, pending Meng's review): `EvaluatorRefused` has no slot for them and its `presumed` still lists the input that a misspelt name left out; `l4 batch` warns whatever a row's status.
    An MCP answer's warnings are put in the names the tool lists, as an error's text is.
    `presumption` and `evalBackend` sent among a REST request's arguments are not inputs, and the warning says they are read beside `arguments`.
  - M1's refusal is kept where a default is taken, with its own text, which says why (`Something left out beside it takes its TYPICALLY default`).
    It is stricter than a warning, and is not loosened.
    The other two reasons do not speak of `TYPICALLY` (`L4.Presumption.unknownNamesText`, one function for every surface).
  - "Did you mean" is given for these two only when the nearest input is close (within two edits, or a third of the name's length, and fewer edits than either name has letters), because a label column or a dropped input is not a misspelling and a guess for it is noise; M1's refusal names the nearest whatever the distance, as it did.
  - Top-level names only. A misspelt field of a record input, or a name in a list, is as M1 left it: refused where a field left out takes a default, and otherwise ignored without a word.
    The service's query-plan endpoint is not changed: its `arguments` are keyed by an atom's `unique`, its `atomId` or an input name, and it does not go through `refuseUnknownArguments`.
    The service's own keys are never reported: `presumption` and `evalBackend` are read beside `arguments` (`FnArguments`), and an MCP call's `presumption` is taken out before its inputs are built (`McpServer.hs`, `buildMcpCall`).
  - Consequence to weigh: under hard, every row of a CSV with a label column is refused; the way out is to drop the column or to run soft.
    An MCP or batch-endpoint caller that sends `startTime` or `events` to an ordinary rule (they are arguments there, `jl4-service/test/IntegrationSpec.hs`, "a startTime or events sent to a rule with no input of that name") now gets a warning in soft (`warnings` in the MCP answer, `@warnings` in the batch case) and a refusal in hard.
  - _Alternative not taken:_ a warning in each row's `diagnostics`. It would put the warning in the output, so a file with a label column would change on every row and a `success` row would carry a non-empty `diagnostics`, which a reader takes for a problem; the end-of-run line on stderr keeps the output as it was.
    For the service the equivalent is an entry in `presumed`, which lists defaults and not names, so a field of its own was chosen; its name, `warnings`, is assumed too.
- **`{}` as a value means `null`, on every path, records included (review M2).** T3: "`{}` means `null` until it is retired". So `{}` on a record input or field never takes a default and is refused, naming it (`Field 'cfg' is {}, which means the value is not known: supply a value`), and on a `MAYBE` record it is `NOTHING`. The same holds for `{}` as a list element. The service now sends an uncertain value to its wrapper as `{}` rather than `null`, so that a refusal spells what the request sent; the decoder treats the two alike. A whole batch row `{}`, or a rule's own `JSONDECODE` of `"{}"`, is the object being decoded rather than a value inside one, and still supplies nothing, so every default applies. A record with every field defaulted is spelled `T WITHAL` (ARCHAISM, ruled 2026-10-09; §4.3). _Alternative:_ `{}` on a record input means "a record with nothing supplied", on both paths (the service would then have to stop reading `{}` as uncertain for a record).
- **A CSV record whose cell count is not the header's is refused, naming its line (review M4).** A short record used to take the defaults of its missing cells, and a long one lost its extra cells, both with status success. Such a record is now an error row (`Line 3 has 1 cell, but the header has 2, …`), counted against `--continue-on-error` like any other, with the cells it had as its `input`. Line numbers count physical lines, so a quoted cell holding a line end moves the next record's number. An unquoted line holding only spaces or tabs is blank and skipped, in a one-column file too; a quoted `""` or `"   "` is a row whose cell is absent (T3c). _Alternative:_ an unquoted whitespace-only line in a one-column file is a row, whose cell is absent.
  - **RULED 2026-10-13 (RAGAMUFFIN).** Meng confirmed the refusal as built, by trigger word in GM's window at 11:33:40Z: `l4 batch` refuses a CSV record with fewer or more cells than the header, naming its line. No conditions; no note.
  - **RULED 2026-10-13 (BLANKSLATE).** Meng confirmed the blank line as built, by trigger word in GM's window at 11:33:40Z: in a one-column CSV file an unquoted line of only spaces or tabs is a blank line and not a case; to give an empty value, write `""`, which per R4 is a case whose cell is absent. The alternative above is not taken. No conditions; no note.

W4 and W5 share a mechanism: a named supply site that can see the callee's defaults (§4.2).
W7 is withdrawn (HAIRCUT, ruled 2026-10-12): a default is a literal or a nullary constructor, which is what lets the checker copy it into a call site and carry its type with it.
The expression-default text of R8 rule 3 is kept in `IMPLICIT-PROPS-DESIGN.md` §11.5 as the record of what was ruled on 2026-09-04, with the reversal written beside it.

**What does not change.**
Positional calls (R8 rule 1).
`WITH` as the one override (R9).
The JSON boundary's treatment of an absent `MAYBE` field as `NOTHING` (D7.3).
The query plan's use of a boolean default as a soft prior (`VizExpr.hs`, `typicallyTrueWeight`).
That prior orders questions and never answers one, which is already the one behaviour applied to elicitation.

### 4.2 W4 and W5, as built (2026-11-17)

**Status.** Built on `feat/typically-in-file` and merged in legalese/l4-ide#840 on 2026-11-24 (the words "not merged" and "no pull request" in the rest of this section describe the branch as it stood on 2026-11-17). It was carved from two earlier drafts (a W4 and W5 branch, and an enum-payload branch) onto the `unstable` of 2026-11-17, not rebased. What ran, and what did not, is under "Checks run" below, and each commit message says what its own tests were.

**One mechanism for both: a named application that leaves a defaulted input or field out checks as a COMPLETE application.**
`supplyAppNamed` asks the callee's table of defaults (`CheckEnv.visibleInputDefaults`) before it reports an input missing, and adds the default as one more named argument that carries a `DefaultFill` mark (`L4.Syntax`).
Only a named site reaches it, so R8 rule 1 holds without being checked: a positional site keeps its arity error.

- **The tables.**
  A rule's come from its checked signature (`functionInputDefaults`; a `WHERE` rule's through `withExtraInputDefaults`), a record's from `withCheckedFieldDefaults`, which checks every `DECLARE`'s field defaults once before the first body, so that a construction before its `DECLARE` in the file sees them.
  Both are keyed by the callee's `Unique`, so an `AKA` and a section-qualified spelling find the same entry.
- **Across an `IMPORT`** (O2).
  The tables travel as `implicitReaders` do: `CheckResult.inputDefaults`, `unionImportedCheckEnv`, `tcdInputDefaults`, the language server's `TypeCheckResult`.
  The recorded type of a default is dropped on the way out, because it was inferred in the exporting module; a literal carries its type with it, so nothing reads it.
- **Why a complete application and not a gap.**
  Every consumer of the checked tree then sees every argument: the evaluator, discharge, the exporters, the MLIR lowering and the document renderer, and none has to know defaults exist.
  The one exception found, and fixed, is DMN: its rule rows tell a constructor from a variable by the name's resolved info, so the added name keeps it (`jl4/tests/DmnExport.hs`).
- **The printer leaves an added argument out** (`isDefaultFill`, `L4.Print`), so `l4 batch`, which prints a module and runs it again, re-checks to the same fill.
- **The event.**
  An application registers an added argument with the presumption registry (`FromNamedApp`), so it is reported the first time it is forced and not before.
  A default that is a bare constructor gets a cell of its own (`allocateArgument`), because a bare constructor is normally the one cell every use of that name shares.
- **The atomIds do not move.**
  A new `Extension` field would have moved every atomId, which is the hash of `show` of a term with its annotations emptied (`L4.Viz.AtomKey`); `Show Extension` is written by hand and prints `defaultFill` only when it is set. `QueryPlanSpec`'s pinned ids pass unchanged.

**What it does, by ruling.**

- **R8 rule 1 / W4.** `` `scaled` WITH base IS 10 `` takes `rate`'s default; `scaled 10` still says "expects 2 inputs, but here it is given 1"; an input with no default is still asked for; a misspelt name is still an error of its own (`not-ok/tc/typically-named-site.l4`).
  One misspelling cannot be caught: a name that is itself another input the callee reads, a section `GIVEN` the call may override.
- **T1, D7.3 / W5.** `Paint WITH coats IS 2` takes every other field's default (a number, a string, a boolean, an enum constructor, `NOTHING`), in any order of the written fields.
  A field with no default is still required, and a positional construction still gives every field.
- **T1's check error.** A `TYPICALLY` on a field with a `MEANS` clause is `TypicallyOnComputedField`, read off the parsed module because `desugarComputedFields` moves the field out of its record, and its default with it.
- **p10.** A default naming something that is nowhere in the module is reported once, as that, on a record's field, which is checked once every name is in scope. On a rule's input it is not: the signature is scanned before the definitions after it, so the same name may be a definition of the file, and the default gets the literal error and its hint as well (`not-ok/tc/typically-unresolved.l4`, `typically-non-literal-input.l4`).
- **T4, T4b, T6, T6b: O1, ruled 2026-10-11, option B.**
  The mark was made with no note (source: legalese/l4-ide#551, in the spec as its branch carries it).
  Its condition 3 (whether a rule's own `JSONDECODE` follows) was answered in chat on 2026-10-11 by the word DECODERRING: it follows, in both modes; the draft records the word and not a sentence.
  A default a named site or a construction took is inside the rules, where no request can supply it, so `presumed` lists it in both presumption modes, as `WITH rule: input` (`WITH Config: timeout` for a record), only if the answer read it.
  A rule's own `JSONDECODE` follows, listed as `JSONDECODE T: path` in both modes (condition 3, DECODERRING, ruled 2026-10-11).
  `presumed` has three string shapes, told apart by prefix: an input's name or path, `WITH ...` and `JSONDECODE ...`.
  The published description of `presumed` says so (OpenAPI text, the service README, the batch page).
- **O2, ruled 2026-10-11, option A, with no note (source: legalese/l4-ide#551, in the spec as its branch carries it).** A default crosses an `IMPORT`; the reference page says an imported default follows its file, and that writing the input at the call pins it.
- **O3, ruled 2026-10-11: the narrower rule.**
  The card was marked `accept`, option A, with the note _"Would prefer the more principled alternative."_; the maintainer then answered in chat on 2026-10-11: _"Narrower rule."_
  One choice inside the narrower rule, whether a rival that lacks a name the site writes is ruled out, was put as an assumed choice, and the answer in chat on 2026-10-11 was: _"Re your flag of the third: my lean is in whichever direction is less footgun."_ (source: legalese/l4-ide#551, in the spec as its branch carries it).
  A named site whose callee has an overload takes a default unless another rule of the name FITS what the site writes, so a default never decides which rule an under-specified site means (`siteTakesNoDefault`, `rivalFitsSite`).
  The checker records, on each branch of its search, the callee it chose among several candidates and the types of the others (`CheckState.overloadedCallees`); the site reads it straight after its name resolves, from a mark cleared just before.
  `mergeAlike`'s outcome merge does not look at it, and the read comes before any merge; `ok/typically-overload-*.l4` pin this.
- **O4, ruled 2026-10-11, option B**, with the note _"Accept B as the target, and keep A until B lists."_ (source: legalese/l4-ide#551, in the spec as its branch carries it). Listing a default of an event's party or action record, soft taking it and hard refusing it, was the target. **O4 B is parked (2026-11-18) and A stays, as the note says**: the service refuses an event's record that leaves a defaulted field out, in both modes (`refuseEventRecordGaps`), a nested record included, and that is the behaviour of this release.
  B was built on `feat/typically-gaps` and reviewed twice, and does not ship in this wave. First, the listing used a retraction in the core evaluator that silently dropped a default the verdict rested on, measured on an argument's default and on a default the rules took, and not only on an event's record. Second, covering an event that is skipped, for every way it can be skipped (its action, its party, `PROVIDED`, an act before its window opens), needed more core change, at medium risk.
  The review and the reproducers are to be written up in `specs/todo/O4-B-EVENT-DEFAULTS-PARKED.md` on the branch `feat/o4-b-event-defaults`; that file was not on the branch on 2026-11-18, when this was written, and the branch holds the build.
  The card's condition 3, that the published schema stops promising the default for an event's record, is its own change on the branch that owns the event schema, and is not here: it is a precondition on landing this branch (U4, constraint 3, below), and on this branch alone the schema still promises a default that the service refuses to take; the integrated wave carries the change (2026-11-18). **It is not moot: B is parked, so A stays and the schema must stop promising the default.** It is to be carried by the branch `feat/typically-event-schema`, a port of the local `fix/event-schema`, and this branch must not land before it.
- **O4 has no surface since card DEON, option B, no note, 2026-12-04, bench https://claude.ai/artifact/AwhqqAi3H2G2DoH1jkihzn collection gm-court-1203:** the service no longer replays events, so `refuseEventRecordGaps` and the published event schema went with its contract path (`specs/done/DEONTIC-TRACE-API-SPEC.md`, DEON).
- **O5, ruled 2026-10-11, option A, with no note (source: legalese/l4-ide#551, in the spec as its branch carries it).** `l4 nlg` and `l4 render` mark a value the checker added: "`rate` is 3 by default" in a sentence, "red (by default)" in a field list or a table cell.
  The mark does not cover a default taken at the root of a section `GIVEN`; the `presumed` list is the account there.
- **O6, ruled 2026-10-11, marked with no option**, and the note _"B seems more principled and correct. Discuss if you disagree"_; the card had recommended A as an interim (source: legalese/l4-ide#551, in the spec as its branch carries it). So the owner is behind its section, B. The owner in a `presumed` entry is the rule's or record's declared name behind the headings it is declared under (`WITH Pricing.scaled: rate`), not an `AKA` alias and not a mixfix rule's canonical pattern.
- **Cards O1 to O6: the marks and the conditions, as #551's spec recorded them.**
  The six decisions were put to Meng on a bench ("Overnight Decisions", claude.ai artifact `SBzUtX1ZvZiofka1L8GeAr`, db collection `l4-overnight-1011`) and ruled on 2026-10-11.
  The times and the conditions below are as that spec carried them; the card store was not read for this record.
  - **O1:** `accept`, option B, marked at 12:54:16Z, with no note.
    Conditions as printed: (1) the tests and documents that say "hard only" change in the same commit, rewritten rather than deleted, and so do the published descriptions of `presumed`, the OpenAPI schema text first; (2) the service README says that `presumed` entries come in more than one shape; (3) Meng says whether a rule's own `JSONDECODE` follows.
    He answered (3) in chat on 2026-10-11 (21:29 +0800, 13:29:00Z) by the word DECODERRING: it follows, listed in both modes (§4.1).
  - **O2:** `accept`, option A, marked at 12:55:40Z, with no note.
    Conditions as printed: (1) the TYPICALLY reference page says that an imported default follows the imported file when it is edited, and that writing the input pins it; (2) A holds only together with O1 = B, which was ruled; (3) #557 and #558 stand on it, and the dropped type is W7's debt.
    HAIRCUT (2026-10-12, §4) withdrew W7, so there is no debt: a default stays a literal, and a literal carries its type with it.
  - **O3:** `accept`, option A, marked at 13:06:57Z, with the note "Would prefer the more principled alternative."; the chat answer "Narrower rule." followed at 13:25Z on the same day.
    Conditions, as #551's spec states them (it paraphrases the card): (1) an overload which types alone would settle still needs the defaulted input written out; (2) the sentences calling the arity case "still ambiguous" are reworded; (3) any relaxation is the narrower rule and never the guard switched off.
    Condition (1) does not apply to the narrower rule, which is what was built (`ok/typically-overload-fit.l4` answers 30); (2) and (3) stand.
  - **O4:** `accept`, option B, marked at 12:58:25Z, with the note "Accept B as the target, and keep A until B lists."
    Conditions as printed: (1) B ships only with three service tests, for an action record and a nested record too: a default that is read shows soft answering with the field listed in `presumed`, an event skipped by an expiry or an earlier mismatch lists nothing, and hard refuses; if the listing cannot be made to hold, A stays; (2) B still accepts the constructor-keyed nested record that clients send today; (3) until B lands, #551 merges with A as built, and the published schema stops promising the default for event records, as its own change to `unstable`; (4) under B a verdict can rest on a defaulted event field that the client left out although the request states the party in arguments, which the list shows and does not make correct.
    B is parked (above). The conditions are the card's and are written for B's shipping, so this record reads (1), (2) and (4) as binding any later shipping of it, and (3) as the precondition recorded above.
  - **O5:** `accept`, option A, marked at 12:59:17Z, with no note.
    Conditions as printed: `l4 render` marks the same value where it prints a field list, a construction or a table row, in the same change; and the phrase is documented at `doc/reference/syntax/README.md` (frame words) and `doc/reference/types/TYPICALLY.md` (how a default surfaces), including that the mark covers a named call or a construction and not a section `GIVEN` default.
  - **O6:** `accept`, marked at 13:01:32Z, with no option and the note "B seems more principled and correct. Discuss if you disagree"; the card had recommended A as an interim.
    The card's own condition on B: the quoting is ruled first, and imports and `WHERE` locals stay merged.
    The quoting was built meanwhile and is listed below as assumed, not ruled, still owed its ruling.
- **HAIRCUT, ruled 2026-10-12** (the ruling and the two sentences it was given in are in §4). A default is a literal; the error that refuses another says to put the logic in an `OTHERWISE` branch with a `MAYBE` input.

**Payload fields (Lane C L7, ruled 2026-10-12, option B).**
A `TYPICALLY` on a payload field of an enum constructor works as on a record field: `Rect WITH height IS 5` takes `width`'s default, and `Circle WITHAL` takes `radius`'s.
The ruling's words, verbatim, 2026-10-12 in chat: _"Ah. B makes sense: we have sums-of-products and therefore our treatment of plain records (products) should carry across to records-in-enums. Right?"_ and then _"L7 accept B, ruled."_ (source: legalese/l4-ide#685, its body and its spec).
The card was L7 on the bench "Lane C Rulings", and its mark was written into the store by Claude from chat (as #685's spec records it; neither side gives a link, and the store was not read).
Its six conditions, as built:

1. A `MEANS` on any payload field is a check error of its own (`MeansOnAlternativeField`).
2. The schema stops listing a defaulted payload field as required (`JsonSchema`, `enumWithPayloads`).
3. The reference page says so, and that `l4 batch` cannot be given an alternative that carries data (`{"tag":"Circle","radius":2}` is not read as a `Circle`), so the default applies where the alternative is built in the rules.
   Since the sync of `main` into `unstable` on 2026-12-04, a case can give such an alternative, `{"Circle": {"radius": 2}}` (#779; card J1, option A), to `l4 batch` and the service alike, and the reference page now says that every field must then be given: neither reader takes a payload field's default, while the schema of condition 2 still says it may be left out (measured on the merge branch, 2026-12-04).
   Whether the readers should take it, as L7's reading of records carrying across to records-in-enums suggests, is open and not ruled.
4. docassemble pre-fills the payload field's follow-up question, and the `DA-TYPICALLY` note lists it.
5. `T WITHAL` reaches alternatives that carry data (`recordInputDefaults` has an `EnumDecl` case).
6. This section records it, with `IMPLICIT-PROPS-DESIGN.md` (R8's T1 copy) and the skill's entry 7.4; the l4-plugin bundle is not regenerated here.

Assumed, not ruled (recorded on #685's branch; the code does it, in `checkFieldDefaults`): a payload field's default is checked in the same phase as a record field's, so HAIRCUT's literal-only rule applies to it unchanged.
At the card's drafting, 2026-10-11, 0 of 1,269 l4-ide `.l4` files and 0 of 1,383 commons `.l4` files put a `TYPICALLY` on a payload field (counted on that branch); `ok/typically-payload-field.l4` has been added since, so the count is not current, and it was not repeated here.

**Rulings of the bench of 2026-11-17** (bench `https://claude.ai/artifact/2LFadmbWc6NMJ7z1fNdyum`, db collection `typically-rulings-1117`; each line carries the card, the option and every condition).

- **U1, ruled 2026-11-17: declined; R8 rule 1 stays.** The maintainer's lean before opening the recommendation was "Decline"; the card recommended decline; marked decline at 14:09:46Z, with no note. A rule's own defaulted input and a record field may be left out only at a named call; a positional call or construction gives all of them; a section input flows, or takes its default, at either kind of call.
  Conditions: (1) the docs say it in one sentence about a rule's own inputs and record fields, and the five-runtime test (a file, `l4 batch`, `/evaluation`, `/evaluation/batch`, MCP) is the acceptance check; (2) the arity error of a rule with a defaulted last input names the `WITH` form, assumed, not ruled, in its own commit (built: "typecheck: the arity error of a call by position names the WITH form"); (3) positional omission is posed again once the named half is in use, with a count of its uses.
  The one sentence is in the Behavior list of `doc/reference/types/TYPICALLY.md`.
- **U2, ruled 2026-11-17: accepted, option B** (the card recommended A; the mark is B), marked at 14:13:52Z, note verbatim: "Let’s be lax now; we can be stricter later."
  A redeploy that changes a published default is accepted and reported, not rejected.
  Assumed, not ruled: the sidebar's deploy review lists each changed default (rule, input, old, new) as a notice that does not block, before the deploy is applied; the job result carries the same list; `l4 deploy` and `l4 redeploy` print it; one test case file is shared by the service and the sidebar checks; the pages that list what is breaking say a changed default is reported, not blocked; the BREAKING counter does not move.
  It closes the gap recorded at "review m3" (§4.1).
  Not built on this branch.
- **U3, ruled 2026-11-17: accepted, option A, with no note** (marked at 14:12:15Z). MCP gets a reserved `presumption` argument, `soft` or `hard`, with the name and values it has over HTTP and in `l4 batch`; it is read on every function tool and advertised in every function tool's `inputSchema`; on a deontic tool it sits beside the other arguments; a flat tool that has an input of that name, tested on the sanitized name, is refused when the tools are listed; WebMCP gets the same key in the same change; the reference page and a legalese-cloud MCP page say that MCP can set `hard`; `hard` means what it means after this in-file port.
  It replaces "The MCP tools take no `presumption` and evaluate soft" (§4.1).
  Not built on this branch.
- **U4, ruled 2026-11-17: accepted, option C, with no note** (marked at 14:12:47Z): no fixed order for the work after the in-file piece, with three constraints: (1) the sidebar's two halves go to one builder; (2) the five-runtime test is measured again before any port to `main`; (3) the schema change of O4's condition 3 is settled before the in-file piece lands, and is moot if O4 B is built. (2026-11-18: O4 B is parked, so the "moot if" does not apply, and constraint 3 binds; see O4 above.)
- **2026-11-17: `TYPICALLY` reaches `main` as one topic pull request once the four requirements of smucclaw/l4-ide#1072 are met.**
- **2026-11-17: the VS Code sidebar work and the four gaps (smucclaw/l4-ide#1021, smucclaw/l4-ide#1000, O4 B and WebMCP) are in this wave.** (2026-11-18: O4 B was built and is parked; it does not ship in this wave, see O4 above.)
  The in-file work alone closes none of them: #1000 still reproduces under `l4 batch` on it. On the integrated wave, #1021 and #1000 are closed by the gaps work, WebMCP is built on the service branch, and O4 B is parked.

**Assumed, not ruled.**
A choice that has a commit of its own is named by that commit's subject, so that it can be reverted alone; the rest are inside the commit that built the behaviour and cannot be.

- A written `ASSUME`'s input default is not honoured at a named site, in the file that declares it or in one that imports it, which is what W6's deferral leaves (`not-ok/tc/typically-assume-input.l4`). Commit: "a written ASSUME's input default is not honoured at a named site".
- The performer of an action is read in the callee's declared order only where the checker filled a default, because a filled default comes last and the written order would skip the field that was left out (`bodyRead`, `declaredOrderArgs`). Commit: "the performer of an action is read in the declared order only where the checker filled a default".
  The wider reading, always the declared order, is not on this branch: it changes a verdict with no default involved (`PARTY Bob MUST (Msg WITH recipient IS Alice, sender IS Bob, ...)` is rejected on `unstable` and was accepted), so it is offered on its own as the maintainer's call, on the branch `feat/performer-declared-order`.
- How an owner is quoted: each part that L4 would write in backticks has them, so an entry splits back into headings and rule (`presumedOwner`). Commit: "an owner that needs backticks is written in backticks".
- A decode names its record behind its heading, as the `WITH` entry does (`recordOwners`), for the evaluated module only; a record under a heading in an imported file is still named bare, because the headings of an imported module do not reach the evaluator and carrying them changes the format of `bundle.cbor`. Commit: "a JSONDECODE entry names its record as it is declared, behind its heading".
- The how-to lines of the literal-default error. Commit: "the literal-default error points at the OTHERWISE branch and a MAYBE input".
- The arity error's paragraph that names the `WITH` form (U1 condition 2): its wording, that it is shown for a record constructor too, and `<value>` as its placeholder. Commit: "the arity error of a call by position names the WITH form".
- The wording of the two `T WITHAL` errors that now carry a flag, and that "cannot have a default" is decided by the presence of a nullary constructor of the field's type, every doubt answering that it can. Commit: "a non-literal default on a rule's input gets the literal error and its hint again; the WITHAL errors offer only what can work".
- `Show Extension` by hand, which keeps the atomIds where they were. Alternative: derive it and restamp the four ids in `QueryPlanSpec` and in the TypeScript fixture another repository pins. Commit: "an annotation can carry a DefaultFill, and show of it is unchanged until it does".
- Inside the commit "a TYPICALLY default applies at a named call and at a record construction, in a file and across an IMPORT", and not separable from it: the wording of `TypicallyOnComputedField`, that the missing-input message lists only the inputs that have no default, and the bounds of O3's check, all on the loud side (a rival whose type is still being inferred, or a bare definition at a site that supplies only section binders, counts as fitting; a rival that lacks a name the site writes is not ruled out; a written value that itself contains a named call, a record construction included, is not checked against a rival, which keeps nested calls linear).
- Inside the commit "`T WITHAL` builds a record with every field's TYPICALLY default", whose message carries no such label: the six limits of §4.3 and that `IncompleteWithal` says "record" for an alternative.
- Inside the service commit ("an event's party or action record that leaves out a defaulted field is refused, in both modes"): the wording of the refusal ("Missing required field 'events[0].party.licence' ..."). The refusal itself is O4 A, ruled.

**Limits that stay, stated on the pages.**
The published schema describes a nested record inside an event's party or action as a plain object, while the service's wrapper reads a nested record only keyed by its constructor (`{"Address": {...}}`); the branch `fix/event-schema` carries a constructor-keyed fix, and nothing was taken from it (its port, `feat/typically-event-schema`, is carried by the integrated wave: the published schema now describes the nested record keyed by its constructor) (`recordsIn` in `jl4-service/src/Backend/Jl4.hs` reads the nested case that way).
Two declarations with the same name under the same sections give one `presumed` entry: the same name in two imported files, a `WHERE` or `LET` local, which is named bare, and two rules of one name in one section, each with its own default.
A decode into a record declared under a heading in an imported file is named bare.
`presumed` has three string shapes where a structured entry would carry the origin, the owner, the path and the declaration line; that is a change of the wire, not made here.
Until §4.4, `#EVAL` listed no default, and the trace printed the value used and did not say it was a default; §4.4 (W8 and W11) does both.

**Checks run** (local, 2026-11-18, on this branch; none of them is CI):
`etc/verify-branch.sh` in full (build, `jl4-test`, `l4-cli-test`, `jl4-core-test`, `jl4-service-test`, the corpus-golden, canon-citation, canon-mirror and docs checks, the parse-scaling, service-restart and CRLF probes), and by hand `jl4-lsp-test`, `jl4-mlir-test`, `jl4-websessions-test`, `jl4-proleg-burden` and `jl4-proleg-roundtrip`.
The script's prettier step fails on one TypeScript file, `ts-shared/l4-highlight/src/tokens.ts`, because that package's config is not installed in a fresh worktree; the changed markdown passes prettier 3.4.2 by hand.
The evaluation differential of `CLAUDE.md` §3.2.1 ran on the binary of the first full gate, over 493 files: 489 identical, one different only in a file name inside an error message, and three whose printed form does not re-parse (a multi-argument `WITH` laid out over several lines inside `#ASSERT (...) EQUALS n`, a defect of `unstable`, #558) and give identical results once the arguments are joined.
Not run: the DMN engine harnesses, the go selftest, WASM, Nix and the TypeScript checks.

**Not built here.**

- W6 (`ASSUME ... TYPICALLY`), deferred (§4).
- T4b's check-time warning on a construction that restates a field's `TYPICALLY` literally.
  It would add diagnostics to files in the vendored canon mirror, which this repository may not edit; it can land once canon has dropped the restated constants it can drop and the pin is bumped.
- ~~The trace rendering of the event (W8's second half).~~ Carried in §4.4.
- O4 B: a default read from an event's record is LISTED in `presumed` instead of refused under soft. Parked on 2026-11-18, not shipping (see O4 above); here the service refuses, as O4 A says.
- `l4 batch` fails, loudly, for some arrangements of an exported rule whose input type shares its name with a type declared in a different section.
  It is not a `TYPICALLY` limit, and no default is needed to reach it; it is recorded in `specs/as-built/batch-cli.md`, "Limits and known defects" (measured 2026-12-04), and in the `l4 batch` section of `doc/tutorials/getting-started/l4-cli.md`.

### 4.3 `T WITHAL`, T1's open spelling, as built (2026-11-17)

**ANSWERED 2026-10-09 (ARCHAISM).**
The words, 2026-10-09 05:29 +08: _"Yes let's go with WITHAL and I take your standalone recommendation re combining with overrides. One other advantage is a grep regex can be constructed to return both WITH and WITHAL should anyone want to search for constructors that way."_ (source: legalese/l4-ide#551, in the spec as its branch carries it.)
`T WITHAL` is a construction that takes every field's default and writes none.
It is a new keyword, lexed beside `WITH`.
It stands alone, so one construction does not get two spellings: an override is `T WITH a IS v`, and `T WITHAL a IS v` is a parse error.
A field of `T` with no default is a check error that names it (`IncompleteWithal`).
Bare `T` stays the constructor.
`T WITHAL` and a decode of `{}` agree where every field has a `TYPICALLY`.
The doc page says that `WITH(AL)?` finds both spellings in a search.

How it is built.
The parser reads it as the node a `WITH` already parses to, `AppNamed`, with an empty list and the same three annotation slots, so exactprint round-trips it and `Extension` is untouched.
`inferWithal` fills it through `fillDefaults`, which a `WITH` that runs out of written arguments also uses, so the checked tree is a `WITH` that omitted every field, each argument carrying its `DefaultFill`.
Every consumer therefore sees what it already sees for a `WITH` that omitted fields, and both presumption modes list each default as `WITH T: field`.
`L4.Print` prints a named application with nothing written as `T WITHAL`; it printed bare `T` before, a different expression.
A constructor with fields is told from a nullary alternative and from a rule by its declaration: this module's own from `declareDeclarations`, one from an `IMPORT` from the table `recordInputDefaults` builds, which has an entry for every record constructor and every enum constructor that carries data, empty when no field has a default.

`WITHAL` is a reserved word: a name spelled exactly so needs backticks, and `withal` stays a name, because keywords are matched by their capitals.
No tracked file of `jl4/`, `jl4-core/libraries/`, `doc/`, `skills/`, `specs/`, `etc/` or `ts-shared/` used the word at `origin/unstable` on 2026-11-17 (`git grep -i withal`); other repositories were not searched on that date.

**Assumed, not ruled** (each is easy to loosen and none is easy to tighten later).

- It reaches records and alternatives that carry data: that is L7's condition 5, ruled, and not assumed. A rule, a field and an alternative that carries nothing are refused, with a message of their own for the last.
- A record with no fields takes `T WITHAL` and is that record.
- It is not accepted in a pattern.
- A name after it was read as a function applied to the record, so `Paint WITHAL coats` was `coats (Paint WITHAL)`, with no warning.
  Since main's reading of calls was merged into unstable (2026-12-22), a name after it is a parse error at the name; `(Paint WITHAL)'s coats` reads the field.
- Inside an outer `WITH`, a comma after it is accepted and what follows belongs to the OUTER call; no diagnostic is added.
- At an overload (a rule that shares the record's name) the site is the ordinary "multiple definitions" error.
  The explicit `WithalOverloaded` refusal behind it is what keeps a record with no field from resolving by elimination.

**`T WITHAL` and a decode of `{}`.**
They are the same value for a record every field of which declares a `TYPICALLY`.
They differ for a field declared `MAYBE` with no `TYPICALLY`: the decode fills it `NOTHING` (D7.3), and `T WITHAL` is a check error naming the field.
`{}` as the VALUE of a record input is `null` and never takes a default (T3).
`ok/withal-decode.l4` and `not-ok/tc/withal-maybe-field.l4` pin both halves.

**Tests.**
`ok/withal.l4`, `withal-decode.l4`, `withal-import-def.l4` and `withal-import-use.l4`; `not-ok/tc/withal-*.l4` (a missing default, not a record, overloaded, inside a default, a `MAYBE` field, then an override); `lsp/semantic-tokens/withal.l4`; `l4-cli-test` (batch under soft and hard, a record from an `IMPORT`, the name of a type, an empty record rendered); `jl4-service-test`.
`prettyLayout round-trip`, `exactprint identity` and the parser memo check run over every `ok/` file, so over these.
`L4/Print.hs` is in the diff of the branch, so the evaluation differential of `CLAUDE.md` §3.2.1 is owed on the final binary.

---

### 4.4 W8's trace rendering and W11, carried from #552 (2026-12-03)

**Status.** Carried 2026-12-03 from legalese/l4-ide#552 (`feat/typically-w8`, 22 commits, a draft since 2026-10-03) onto the `unstable` of 2026-12-03 (after #926 and #928), on `feat/typically-trace-default-552`: the 13 commits of #552 that change code or its tests, a commit of the tests and goldens that the move to `unstable` changed, and this section with the reference pages.
#552's own spec and documentation commits were not carried; this section and the pages are written from the tree.
The review history of #552 is in its PR body (a first review found six silent defects: five were fixed, and one, F5 below, was deferred) and, for the second round, at its last commit, `718fc0113` (a branch that is not merged), whose spec text is the longer record of what each fix was.
The event it renders (W2+W3, #539, §4.1) was already on `unstable`.
The carry changes the log of events in two ways: an event carries the reference that holds the default, so that its value can be read when the directive ends, and the key that drops a repeat now includes where the default was declared, so two defaults of one name declared in different places are two events (`presumed` still lists them once each by name, so what `l4 batch` and the service print is unchanged).
Not merged; the PR number is added here when there is one.

**The ruling it carries out** is R8's surface: _"the trace records a defaulted binder as its own event with the declaration line and value"_ (`IMPLICIT-PROPS-DESIGN.md` §11.5), with T6b's "the trace shows every event; `presumed` keeps only those whose binder or JSON path is part of the request".

**RATIFIED 2026-10-09, in chat (the two questions of "What Meng must decide" on #552).**
Meng, verbatim: _"For 552 the two things Meng must decide show status quo tentative decisions that I am happy to ratify as rulings."_

- **W11's `NOTE:` line carries the default's value, one line per default:** RATIFIED 2026-10-09. The alternative, one line per directive naming them all, is not taken.
- **The place quoted is the default's value as built, not the whole `GIVEN` line:** RATIFIED 2026-10-09.

This settles those two questions and no others.
The record of the ratification was a comment on #552 and a commit on its branch (`718fc0113`), neither of which was on `unstable` until this section.

**What is built, and measured on the carried tree on 2026-12-03.**
A default first forced during a traced evaluation emits a `TookDefault` trace action (`L4.EvaluateLazy.Machine.traceDefaultForce`); the trace post-processing turns it into a `TraceDefault` node, laid where the rule that needed the value ran, and one the trace has no step to show is hung on the main expression by `hangUnplacedDefaults` and `completeDefaults` (also for a trace cut off at its display limit).
Every surface says it with one function, `defaultEventText`:

- _Text trace_ (`#EVALTRACE`, `l4 trace`, the editor's diagnostics and inspector): `┌`/`├`-laid like any step, `the rate took its default (declared at rates.l4:2:44-45)` with the value beneath.
  Run on the carried `l4`: `#EVALTRACE doubled` over a section default of 3 prints exactly the lines of the reference page, and `doubled WITH ... IS 5` prints no such line.
- _A named call or a construction_ (W4, W5; not in #552, which was built before them): a default filled there is shown and noted like any other (`#EVALTRACE scaled WITH base IS 10` shows `rate took its default` under `rate TIMES base`).
- _The service's reasoning tree_ (`trace=full`): a node whose `exampleCode` is `presumedName` (the string `presumed` uses for the same default), whose `explanation` is the sentence and then the result, with the author's own file and line on every path (`wrapperTrace`).
- _The graph_ (`l4 trace`, the service's `graphviz`): a node of its own with the same sentence.
- _A plain `#EVAL` or `#ASSERT` (W11)_: one `NOTE:` line per default it took, with its value, as `NOTE: the rate took its default 3 (declared at rates.l4:2:44-45)`; in `l4 run`'s `Notes:` block and the `notes` of `--json`, in the editor's diagnostic and inspector, and after the value in the REPL (which names its own re-printed copy).
  `l4 batch` and the service say it in `presumed` instead.
- A default that was never read has no line; a default is shown once per directive, where it was first read; a `MAYBE` left out with no `TYPICALLY` reads `took its default (a MAYBE left out is NOTHING)`.

**Decided by Claude 2026-10-03 (on #552), carried unchanged, pending Meng's review.**
Items 1, 3, 5, 6 and 7 each have commits of their own on this branch; items 2 and 4 were built into the first trace commits and have none.
Reverting the graph commit or the W11 commit alone conflicts with later commits (checked for both).

1. The graph draws a default as a node of its own (the commit "graphviz: draw a default's event as a node").
   _Alternative:_ leave the graph as it was.
2. Each default shows once per directive, where it is first read; a second reader shows no line of its own, and `presumed` lists the whole answer.
3. The service's node: its code, its two-line explanation and its lack of children for a plain value (assumed, not ruled).
4. The wording of the sentence itself (`took its default (declared at ...)`), which R8 does not give.
5. The `NOTE:` line as the channel for a plain `#EVAL` or `#ASSERT` (W11).
   The ratification above covers what the line says (the value, one line per default), not that a plain directive says it at all.
   _Alternative:_ leave a plain directive as it was.
6. An event that no step of the trace can show is hung on the last step of the main expression, and a trace cut off at its display limit still shows a default it did not reach (the commits "show a default that is first read while the result is written out" and "a trace cut off at its display limit ...").
   _Alternative:_ drop such an event.
7. The REPL and the WASM API's JSON also say which defaults a directive took (the commit "repl, api: ...").

**Decided by Claude 2026-12-03 (in the pull request that builds Time Units U4, dated traces), pending Meng's review.**

8. A dated trace prints a deadline its run has not reached as a date, and working that date out can force a default the run never read.
   That default has a `NOTE:` line of its own, the W11 line followed by `, to work out a date shown above`, among the directive's notes and not in `presumed`, which keeps listing what the run read.
   Only when what forced it shows a date: an obligation with an edge made a date, or a date-order refusal that replaces the result. What an obligation left in days, or an order check that finds the events in order, forced is taken back out of the log and marked a default again (`takeBackPresumed`), so a later read names it; the review of the change measured both printing the line beside no date before this.
   Two limits: a default the start reads is named whenever a date is shown, a `BEFORE` date included, since every obligation reads its clock; and one reached only through a value an obligation left in days worked out first, which a later dated obligation reads already worked out, is not named.
   Measured on the U4 branch before the change: `WITHIN grace`, with `grace` a `TYPICALLY 14` the run never forced, printed `BEFORE 2026-06-24, Wednesday` and no line; `jl4/examples/ok/dated-trace-default.l4` now pins it.
   _Alternatives:_ list it in `presumed` like a default the run took, or leave such an edge relative, as a trace that starts at a number prints it.

**What the carry changed, and why** (each found by a failing test, read before it was fixed):
`Presumed` and `PresumedOrigin` live in `Trace` with `unstable`'s `FromNamedApp`, and `presumedName` names it as `requestPresumed` does (`WITH callee: input`); a rule's own `JSONDECODE` default is in `presumed` in both modes since O1 condition 3 (DECODERRING, ruled 2026-10-11), so the carried service test that expected it absent now expects it present; the `check.sh` test sets `L4_TARGET=unstable` because `check.sh` now compares with a main build by default; two #1118 tests (`l4 run` of an imported contract against the same rules in one file) compare results without the `Notes:` block, because a note quotes the file and the range, and because of the limit below; against `unstable`, twenty-one existing goldens under `jl4/examples` gained `NOTE:` lines and nothing else (none lost a line; the 21st is `typically-multiarg`, which landed in #926 while this was being carried), and the new corpus files `typically-trace` and `typically-trace-where` come with their own.

**Not built, or open.**
_F5 (the name #552's review gave it; W3's registry)._ A section default read through an `IMPORT` has no event, no note and no `presumed` entry; the trace, the note and `presumed` agree.
Run on the carried `l4`: a rule imported from another file that reads a section `GIVEN` with a default of 7 gives 8, with no line in `#EVALTRACE` and no `NOTE:`.
_A ledger row that rests on a default_ has no note: the ledger is forced for display after the notes are taken (unstable's ledger-display pass, which may not change a directive's result), so ``#EVAL (RECORD `a` IS Pr WITH x IS doubled, y IS 5)'s y``, where `doubled` reads a `TYPICALLY 3`, prints `5` and the row `Pr OF 6, 5` with no `NOTE:`; run on the final tree.
_The REPL_ names its own copy of the file (`.repl_eval_0.l4`) and the columns of the re-printed text.
_The browser playground_ shows the value only: the JSON its engine returns has the notes (`L4.API`), and the page's bridge (`ts-apps/jl4-web/src/lib/wasm/wasm-bridge.ts`) has no field for them.
_A default read by a reader that peeks without forcing_ (the deontic machinery) had no event and no `presumed` entry in #552's text; that was not re-measured on this tree.
_A name with a space_ reads as the name is written, without backticks: `NOTE: the surcharge took its default 100`.
Nothing was filed for any of these.
_Owed after this merges:_ the `l4-plugin` bundle is regenerated for the sentence this adds to `skills/encoding-a-subject/assets/check.sh` (repo `CLAUDE.md` §1.0), and the two copies of an older `check.sh` outside this repository that count by a one-line grep (canon's `subjects/sg/penal-code-1871/encodings/legalese-whole-code/check.sh` and `pc-encode/deposit/check.sh`, named in #552's spec text, not re-checked here) are not touched.

**Checks run** are recorded in the pull request's body and gate comment, not here, so that no count in this file can go stale; a local run is not a CI run.

## 5. Rulings this needs

R8 does not reach these.
Each is also a card on the bench "Unknowns and Defaults" (claude.ai artifact `XQk522h6PN2xv8YFPhogJc`, db collection `l4-unknowns-defaults-1001`), where an independent skeptic's objection revised it; each ruling is recorded here when it is made, as the card printed it. T3 and T4 share cards with `UNKNOWN-EVALUATION-SPEC.md` U9 and U8.

**T1. Every defaulted record field may be omitted, not only `MAYBE … TYPICALLY NOTHING`.**
**RULED 2026-10-01.** Meng marked `accept` on bench card T1 at 09:50:46Z, with no note. The ruling, as printed on the card: Any field declared `TYPICALLY` may be omitted at construction _and_ may be absent in JSON (batch, service), taking its default. A `TYPICALLY` on a `MEANS` field becomes a check error. Lands with W4/W5 of #525, after R8's named-site half and after the enum-default scoping fix (p10). How to write a construction with every field defaulted is left open, for a later card.
**Answered since:** how to write a construction with every field defaulted is `T WITHAL` (ARCHAISM, ruled 2026-10-09; §4.3), and payload fields of an enum constructor are L7 (ruled 2026-10-12; §4.2).
**Scope note, 2026-10-09.** This ruling reaches a computed field of a record (`f IS A T MEANS expr` inside a `DECLARE`, `Desugar.hs:265-267`), which is what "a `MEANS` field" names; a `TYPICALLY` on a definition is a parse error today and is ruled neither way, see `presumption-assertion/CONTRACT.md` §7 (proposed, not ruled).
**AMENDED 2026-10-01**, by bench card T1b, which an independent skeptic reviewed before it was folded in. Meng ruled in chat at 10:20Z: _"These are my rulings prior to SEQUEL. Please fold in any additional recommendations due to SEQUEL."_ The amendment, as the card printed it: All three decoders (`Machine.hs:4387-4391`, `Backend/Jl4.hs:436-441`, the wrapper at `CodeGen.hs:431`) read each field's default from its `DECLARE`; a declared default wins. With presumption on, an absent `MAYBE` field with no `TYPICALLY` still becomes `NOTHING` (D7.3). With presumption off (CHUTZPAH), that fallback does not fire: the field is absent like any other. A field with a `TYPICALLY` leaves `required` in `FunctionSchema.hs:219-223` and `JsonSchema.hs:264`, `:333`, landing with or after the decoder change. Spec `:46` and `:144` are brought into line.
D7.3 ruled the `MAYBE` case and was silent on `timeout IS A NUMBER TYPICALLY 30`.
Its principle, "the default is written where the field is declared, never inferred from the type", holds just as well for a literal.
It is additive (p4: every such omission is a check error today). It shortens canon's readings that override one field; the two all-defaults constants of S3 stay until a spelling for "every field defaulted" is ruled; it is ruled now (`T WITHAL`, §4.3), and dropping the constants is a canon change.

**T2. `ASSUME … TYPICALLY` is honoured.**
**RULED 2026-10-01.** Meng marked `accept` on bench card T2 at 09:52:12Z, with no note. The ruling, as printed on the card: An `ASSUME … TYPICALLY d` takes `d` when unsupplied, filled at the root without turning the `ASSUME` into a definition the ladder or schema can see. Pass condition: `QueryPlanSpec`'s atomIds and `viz-adapter.real-module.test.ts` unchanged. In the same change: reword the deprecation warning and `errors/README.md:571`, and update `TYPICALLY.md:150-155` and `ASSUME.md:267`.
**AMENDED 2026-10-01**, by bench card T2b, which an independent skeptic reviewed before it was folded in. Meng ruled in chat at 10:20Z: _"These are my rulings prior to SEQUEL. Please fold in any additional recommendations due to SEQUEL."_ The amendment, as the card printed it: T2 covers module-level 0-ary `ASSUME`s, until W7 lands, when inputs-taking ones are reopened. For an `ASSUME` with inputs, the warning says its default is dropped. For a `WHERE`-local one, the warning's rewrite either drops the `TYPICALLY` or says plainly that it switches the default on. Pass condition, by name: `jl4-service/test/QueryPlanSpec.hs:878-891` and `ts-shared/ladder-core/test/viz-adapter.real-module.test.ts` unchanged; at the schema boundary an `ASSUME … TYPICALLY` behaves as a section `GIVEN` once W2 lands, and W6 names W2 as a dependency for that half.
No golden answer moves: no directive in the three sites' files reads them (§2.1).
It makes the warning's "nothing is broken" true of the migration it recommends.
`ok/typically-basic.l4` stays on `ASSUME` because `jl4-service/test/QueryPlanSpec.hs:878-891` and a TypeScript fixture pin its ladder atomIds; those must not move. Its header, which asserts the metadata-only reading, changes.

**T3. Absent, `null` and `{}` on the wire are three different things.**
**RULED 2026-10-01.** Meng marked `accept`, option B on bench card TU-wire at 09:53:17Z, with no note. The ruling, as printed on the card: Remove `fromMaybe FALSE` at all three sites (`CodeGen.hs:239, 335, 603`), so absent or `null` on the wrapper path is refused or an assumed term, exactly as on the direct path. `{}` means `null` and never takes a default. Retire `{}` after instrumenting the service to see who sends it, since its log does not record argument shapes. (Card TU-wire is shared with `UNKNOWN-EVALUATION-SPEC.md` U9.)
**AMENDED 2026-10-01**, by bench card TU-wire-b, which an independent skeptic reviewed before it was folded in. Meng ruled in chat at 10:20Z: _"These are my rulings prior to SEQUEL. Please fold in any additional recommendations due to SEQUEL."_ The amendment, as the card printed it: Ship the removal of `fromMaybe FALSE` now, binding a missing boolean on the wrapper path to a placeholder assumed term, so it stays lazy (stuck only if read, naming the input), which W1 already specifies. Eager refusal stays only on the direct path (`Jl4.hs:448`), and lazy binding there is its own work item. W2 lands with or before W3 (and so before CHUTZPAH's switch). The `{}` retirement is announced on its own schedule, after instrumentation.
**Pointer, 2026-10-09.** The lazy-binding item named here, for the direct path, is stated as a contract in `presumption-assertion/CONTRACT.md` §5.4, which also extends it to `l4 batch` and every wrapper-path type; ~~that extension is new scope and is open for Meng there (§13)~~ _corrected 2026-10-11: T3's own text above already keeps eager refusal to the direct path only, so the extension was never new scope; Meng accepted it on bench card C1 on 2026-10-10, recorded in CONTRACT §5.4, and `REQUEST-BINDER-SPEC.md` §3.2 specifies it as one root assume, proposed and not built_.
They are the four-cell model of `RUNTIME-INPUT-STATE-SPEC.md` ("The Four-State Model"):

| wire    | cell             | meaning                  | proposed                                                         |
| ------- | ---------------- | ------------------------ | ---------------------------------------------------------------- |
| absent  | `Left (Just d)`  | not asked, has a default | the default                                                      |
| absent  | `Left Nothing`   | not asked, no default    | an assumed term: stuck only if the rule needs it                 |
| `null`  | `Right Nothing`  | "I don't know"           | an assumed term, **never** the default                           |
| `{}`    | (`FnUncertain`)  | "uncertain"              | as `null`, until a ruling gives "uncertain" a meaning of its own |
| a value | `Right (Just v)` | answered                 | the value                                                        |

Today absent and `null` are both refused on the direct path, and FALSE on the wrapper path, which one `{}` anywhere in a request reaches (S1).
The assumed-term row is how a section `GIVEN` with no default already behaves at `#EVAL` (`doc/concepts/legal-modeling/non-answers.md` §3).
It also keeps the reason the wrapper used `fromMaybe FALSE` at all (`CodeGen.hs:93-94`): an input the rule never reads costs nothing.
`UNKNOWN-EVALUATION-SPEC.md` then changes "stuck" to "unknown" without touching this table.

**T3c. In `l4 batch` CSV input, an empty cell is absent, not `null`.**
**RULED 2026-10-02 (SOFTBOILED, in chat).** Raised by session `batch`, whose requirement R2 found that under T3 a CSV user can get a default only by dropping the whole column, so one file cannot let one row take the default while another supplies a value.
Meng's note, verbatim: _"you know, in the original Default design, we had "soft" and "hard" modes of evaluation: in "hard", TYPICALLY defaults were not used; in "soft", they were. that would be a way to resolve the question about how to deal with empties."_
The ruling, as stated when the word was fired:

- In `l4 batch` CSV input an empty cell reads as absent, not `null`.
- Whether an absent input takes its default is T4's presumption switch: soft (on, the default) takes it and lists it in T6's `presumed`; hard (off) uses no default, and the row is an error naming the input.
- JSON and YAML `null` keep T3: it never takes a default.
- There is no per-row CSV spelling of `null`; one is added only when a user needs "don't know, don't presume" on one row of a file that presumes on the others.
- The batch documentation page says so. It is built with W3.

**What was measured.** On the installed `l4` (built 2026-09-28), with probe `secdefault.l4` (section `has capacity … TYPICALLY TRUE`, and an export reading `is adult AND has capacity`): `#EVAL` gives `TRUE`; `l4 batch` with the CSV row `true,` (empty `has capacity`) gives `Expected JSON boolean but got: Null`; with the column omitted it gives `Missing required field 'has capacity' in JSON object`.
The empty cell becomes `null` in `inferCsvCell` (`jl4/app/L4/Cli/Batch.hs:515-516`).

**Soft and hard are T4's switch, under their original names.** The December 2025 design spelled them as directives, `#PEVAL`/`#PASSERT` (soft) beside `#EVAL`/`#ASSERT`, replacing `#EVALSTRICT`/`#ASSERTSTRICT` (`a249d8b41`).
U7 (`UNKNOWN-EVALUATION-SPEC.md` §9) ruled out a new directive, so the choice is the caller's switch, not the module's.

**`MAYBE` inputs.** Today an empty cell for a `MAYBE` input is `NOTHING` (`Batch.hs:497`; `specs/done/BATCH-PROCESSING-SPEC.md:195`; measured: a `MAYBE NUMBER` input with an empty cell took the `WHEN NOTHING` arm).
Under T3c it is absent, and T1b decides it: with presumption on, an absent `MAYBE` with no `TYPICALLY` still becomes `NOTHING`, so nothing changes; with presumption off, T1b's fallback does not fire.
A `MAYBE` input with its own `TYPICALLY` takes that default instead of `NOTHING`, since a declared default wins (T1b).
T1b states these rules for record fields; reading them for a batch input as well is this record's reading, and W3 tests it both ways.

**T4. An exploration mode may switch defaults off.**
**RULED 2026-10-01.** Meng marked `accept` on bench card TU-presume at 09:54:00Z, with no note. The ruling, as printed on the card: One switch on every evaluation, decide mode included, on by default, landing with W3/W4, not with explore mode. Off: an absent input with a default is treated as absent with none (stuck in decide mode, unknown in explore mode). `null` never takes a default either way. The "presuming _x_" mark is ALIBI's `presumed` list. With presumption off, only boolean defaults become planner priors. (Card TU-presume is shared with `UNKNOWN-EVALUATION-SPEC.md` U8.)
**AMENDED 2026-10-01**, by bench card TU-presume-b, which an independent skeptic reviewed before it was folded in. Meng ruled in chat at 10:20Z: _"These are my rulings prior to SEQUEL. Please fold in any additional recommendations due to SEQUEL."_ The amendment, as the card printed it: ALIBI's mark covers every default that took effect, wherever filled, with its declaration line. The off switch withdraws a default only where a request can supply its value; elsewhere the result says "rests on presumed _x_" and does not go stuck. A per-binder override on the wire is left to a later card. Investigator mode is not claimed for a subject until PREFAB, the all-defaults-spelling card and a canon change have landed. A check-time warning flags a construction that restates a field's `TYPICALLY` value literally, which also answers S3's "nothing checks the two agree".
An investigator, or anyone asking what is _established_ rather than what is _presumed_, needs to see `Left (Just d)` as unsettled.
The ladder already has that switch (`respectDefaults`).
Without it, honouring defaults everywhere (W3, W4) strengthens the conversation's original worry instead of answering it.

**T5. Exporters: map or say.**
**RULED 2026-10-01.** Meng marked `accept` on bench card T5 at 09:52:35Z, with no note. The ruling, as printed on the card: Each exporter maps a default only where the target's mechanism means what T1–T4 rule `TYPICALLY` means, and otherwise emits a fidelity note. Where the target always has a default (OpenFisca), mapping is mandatory: writing the first member is asserting a different presumption. Survey all eight `l4 export` formats. Blawx keeps its §5.1 ruling.
**AMENDED 2026-10-01**, by bench card T5b, which an independent skeptic reviewed before it was folded in. Meng ruled in chat at 10:20Z: _"These are my rulings prior to SEQUEL. Please fold in any additional recommendations due to SEQUEL."_ The amendment, as the card printed it: Blawx gets the note channel §5.1 promises, in the emitted header or on stderr, firing for rule `GIVEN`s and record fields as well as section inputs; the two stale doc promises are made true or corrected. yscript refuses a module whose exported rule reads an input with a `TYPICALLY` default, as R5 requires; it gets no channel. OpenFisca maps every default: a literal to `default_value`, an expression to a formula that a supplied input overrides; it refuses only what it cannot map.
The evidence is §2: OpenFisca replaces a default with the first enum member, and DMN and Blawx drop a `GIVEN` default without a word.
**BUILT 2026-10-02** on `feat/typically-w9` (W9, a draft pull request, legalese/l4-ide#550), and **RE-BUILT 2026-12-04** on `feat/typically-w9r` from the `unstable` of that day, with the two changes of bench card N550; not merged.
N550 (decision card, bench gm-court-1203): accept, option A, 2026-12-04, no note, https://claude.ai/artifact/AwhqqAi3H2G2DoH1jkihzn
The two changes, verbatim: "Catala only notes an `ASSUME`'s default instead of applying it, and DMN refuses an imported `ASSUME` it cannot declare."
This supersedes item 8 below for an `ASSUME` (decision 1 in #550's description) and answers the question #550 left open about an imported `ASSUME` (below, "Left for later").
Every other choice listed below stays assumed, not ruled, pending Meng's review.
The survey, the engine evidence and the review records below describe the first build except where they say "re-build".
Surveyed first, with `l4` built from `unstable` at `7768812fa` and again after the change, over eighteen probe modules (one of each place a `TYPICALLY` can sit, in each shape each format admits) and then over every file in the tree that mentions `TYPICALLY`, the new exhibits and fixtures included (40 files, 8 formats, 320 pairs: 254 identical, 66 changed, every change in a file that writes `TYPICALLY`).

| format        | before (probed 2026-10-02)                                                                                                                                                                                                                                                                                         | after                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `dmn`         | silent for all four places; the fidelity report never mentions `TYPICALLY`                                                                                                                                                                                                                                         | `D-TYPICALLY`, lossy, one per default: a rule `GIVEN`, a section `GIVEN`, an `ASSUME`, every record field of every `DECLARE`, the field of a sum type's constructor, and an imported record field that an emitted decision reads; says what the engines do with an omitted input (a top-level input: `null` on Camunda, a model error on KIE; a record component: `null` on both, and neither complains). An emitted decision that names an imported `ASSUME`, which the model cannot declare, refuses the export (re-build, N550)          |
| `dmn-md`      | silent, as DMN                                                                                                                                                                                                                                                                                                     | the same notes, and the same refusal, as DMN                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `bpmn`        | silent: a default on the drawn rule's `GIVEN`, on a section `GIVEN`, an `ASSUME` or a record field it reads                                                                                                                                                                                                        | `P-TYPICALLY`, lossy: the drawn rule's own `GIVEN`, a section `GIVEN` or `ASSUME` its body reads through any rule it reaches (an imported one included), and every defaulted field of a record or sum type it handles (item 15); a reached rule's `GIVEN` only when a call leaves it to its default (re-build, item 17)                                                                                                                                                                                                                     |
| `openfisca`   | a rule `GIVEN` default dropped (OpenFisca's own `0.0`, `False`, `''` applies); an enum default replaced by the first member; **a record field with a default was not emitted as a variable at all, while the formula that reads it still named it**; a section `GIVEN` or `ASSUME` refused as an unbound reference | every default on a rule `GIVEN` or a record field written as `default_value` (a number as a float, a boolean, a string, an enum member); refuses `NOTHING`, a default on the subject, on `period`, on a `LIST OF` field other than `EMPTY`, on the field of a sum type's constructor, and two decisions that disagree about one input's default (as OpenFisca would see it: `TYPICALLY 0` against none is no disagreement); a default that is not a literal (re-build: the checker accepts none, expression defaults having been withdrawn) |
| `blawx`       | silent for a rule `GIVEN`, a record field and an `ASSUME` (the middle end computes an `R-TYPICALLY` note for an `ASSUME` and nothing printed it); a scalar section `GIVEN` is refused (no category subject)                                                                                                        | `R-TYPICALLY`, lossy, on stderr and as `%` lines in the header of the `.pl` dump, for a rule `GIVEN`, a record field, a constructor's field and an `ASSUME` (the channel prints any Blocking or Lossy note, item 1); the `.blawx` YAML is byte-identical                                                                                                                                                                                                                                                                                    |
| `catala`      | rule `GIVEN`: `context` plus a note (R10). Section `GIVEN`, `ASSUME` and record field: silent                                                                                                                                                                                                                      | rule `GIVEN`: unchanged. Section `GIVEN`: the same `context` with an in-scope default, and a note. `ASSUME`: a plain `input` as before, and a note that the default was dropped (re-build, N550). Record field and a constructor's field: dropped, and the notes block says so                                                                                                                                                                                                                                                              |
| `docassemble` | prefill (`default:`) plus `DA-TYPICALLY`, for all four places                                                                                                                                                                                                                                                      | unchanged for the four places; a constructor's field is prefilled too (by the re-build `unstable` already did this); a non-literal default is refused (`unsupported TYPICALLY default`) whichever export carries it, the whole module with it, which was already so                                                                                                                                                                                                                                                                         |
| `yscript`     | compiled a module whose exported rule read an `ASSUME … TYPICALLY` or a defaulted section `GIVEN`, and dropped the default, exit 0                                                                                                                                                                                 | refuses it, naming the fact and its default (R5); a default on a fact the exported rule never reads is not refused                                                                                                                                                                                                                                                                                                                                                                                                                          |

Blawx keeps its §5.1 ruling (the default is dropped, and disclosed).
`BLAWX-EXPORT-SPEC.md` §5.1 and §6 said "dropped with a lowering note in the emitted header", and `doc/exports/blawx.md` and `doc/tutorials/blawx/l4-to-blawx.md` said a lossy `R-TYPICALLY` note "is emitted"; none of that was true, because nothing printed the middle end's report.
It is now true, and those three places say where: standard error and the `.pl` header.
`etc/blawx-tier1-harness.py` runs the new `defaults` seed under s(CASP) against the L4 oracle (158 of 158 queries pass over every seed).

The "can't map" path is the fallback in every backend.
`L4.Interchange.Typically.classifyDefault` has an arm, `DefComputed`, for a default that is not a literal, and each backend matches on it.
The checker accepts only a literal (§2, p5; expression defaults were withdrawn, §4), so no source text reaches that arm; `jl4-core/test/TypicallyExportSpec.hs` rewrites a checked module's defaults into expressions after the fact and asks each backend what it does.
OpenFisca and yscript refuse it, Catala lowers a rule `GIVEN`'s or a section `GIVEN`'s as the in-scope definition and notes an `ASSUME`'s, DMN, dmn-md, BPMN and Blawx print it in their notes, and docassemble refuses the module.
Nothing drops it.
The first build lowered it in OpenFisca to a formula on the input variable; the re-build does not carry that, and refuses it instead (decided by Claude 2026-12-04, pending Meng's review: the formula path is unreachable since expression defaults were withdrawn, and `unstable`'s rewrite of the lowering would have needed it built again).

Engine evidence (nothing here is a golden alone):

- OpenFisca: all eleven `roundtrip_check.py` cases pass in `openfisca-core` under Python 3.12 and `numpy` 2.1.3, including the new `defaults` case (an omitted input takes the source's default; a supplied one overrides it). Control: the module the unmodified `l4` writes for the same source raises `VariableNotFoundError` for the defaulted field, and the module with the new `default_value` lines deleted answers 0.0 where the source says 3000.
- DMN: `etc/camunda-dmn-check` (JDK 21, zeebe-dmn 8.7.6) and `etc/kie-dmn-check` (JDK 17, KIE 8.44.0.Final) evaluate the new `defaults` exhibit, all eight values as expected on each. With `rate` and `income` left out of the context, measured the same day: Camunda answers `the_fee` null and `the_band` 1 (a decision table over a null input falls to its `OTHERWISE` row, where the default `TYPICALLY 50000` gives band 2), and KIE reports `Required dependency 'rate' not found` and skips both decisions. The note's wording is that measurement.
  The review then measured the record component the first measurement had not (`jl4/examples/dmn/defaults-omit-component.cases.json`, with `c`'s `timeout` left out): both engines read `null`, and KIE reports the decision `SUCCEEDED`, so a missing component is not a missing input on KIE.
  The note for a record field says that, and two opt-in engine legs pin it.
- Catala: `etc/validate-catala.mjs` typechecks and proves all thirteen goldens and `clerk test` passes 83 of 83. A hand-written test scope over the new `defaults` golden, run through `clerk run`: the `context` defaults give 280 when the caller omits them and 301 when it supplies `rate: 5.0`, `allowance: 1.0`. No generated test scope can exist for it (a test scope declares no inputs, so a decision that reads a section `GIVEN` or `ASSUME` is not tested), so that probe is not committed.
- Blawx: see above. BPMN and docassemble emit byte-identical documents; only BPMN's report grew.

**The re-build's checks (2026-12-04 and 05, an x86_64 Linux build host, GHC 9.10.3).**
These ran on the re-build as it stood on `unstable` at `b5227f3e0`, before the review below; they were not all repeated after it.

- `etc/verify-branch.sh`: the build, `jl4-test` (5543 examples, 0 failures), `jl4-core-test` (3000, 0 failures, 26 pending), `jl4-service-test` (1004, 0 failures, 1 pending), the corpus goldens, the canon citations and mirror, the documentation checks and the commit trailers pass.
  `l4-cli-test` ran 1658 examples with 25 failures, every one in `l4 prove`'s second-solver block, whose stub solvers run `/bin/cat`, which that host does not have; this branch does not touch `CliTest/Prove.hs`.
  The gate's two formatting findings and its carriage-return warning were fixed afterwards; `l4 export catala`'s CLI tests (46 examples, 0 failures, 5 pending) and the pinned prettier were re-run.
- The exporter differential, `unstable` at `b5227f3e0` against the re-build, both snapshot binaries: the 181 files that mention `TYPICALLY` or import one that does, in all eight formats (BPMN once per regulative rule), and the files that import a module holding an `ASSUME`, in the two DMN formats; 1,678 runs, of which 319 differ.
  Seven exit codes moved, each intended: `dmn` and `dmn-md` refuse `typically-import/dmn-main.l4` (N550); OpenFisca refuses the two new conflicting-default fixtures; yscript refuses three fixtures whose exported rule reads a default (T5b).
  No other DMN or BPMN document moved, and no docassemble output moved.
  Catala's documents move where a section `GIVEN`'s default is now a `context` and where an `ASSUME`'s or a field's dropped default is now noted; OpenFisca's gain `default_value` lines; Blawx's `.pl` dumps gain header notes.
- DMN engines: the opt-in legs (KIE 8.44.0.Final on JDK 17, Camunda 8.7.6 on JDK 21) ran 19 examples, 0 failures; the `defaults` exhibit answers 8 of 8 as expected on both; with the record's component left out, both still answer `null` where the source says 60.
- OpenFisca: the round trips pass 20 of 20 in `openfisca-core` 46.1.1 (`numpy` 2.5.5, Python 3.12), `defaults` among them.
- Blawx: `etc/blawx-tier1-harness.py` passes 158 of 158 queries under raw s(CASP).
- Catala 1.3.0: `catala typecheck` passes on all 16 goldens, `defaults` with its companion; `clerk test` passes 6 of 6 on `defaults` with its companion, a wrong expected value fails it, and a call that omits `allowance` fails to typecheck.
  `catala proof`, a separate plugin, was not built, so that layer did not run.
- Not run: no docassemble or yscript engine; Blawx in its container.

**What the re-build's review changed (2026-12-05).** An independent review probed the re-build after it was rebased; each finding was probed again before it was acted on.

- The DMN refusal tested an imported `ASSUME`'s name against every raw-L4 text in the model, so a name of the same spelling in another decision's own text (a `GIVEN` of its own, say) refused a model that never named the `ASSUME`.
  It now reads only the texts of the definitions that read it, and the refusal lists only the definitions whose own text names it.
  The new CLI case writes, for that shape, the documents `unstable` writes.
- The refusal's advice did not work as worded for an `ASSUME` read by an `AKA` or by a full name (a `GIVEN` of the old name captures neither), or by a computed field (which takes no `GIVEN`).
  Each advice in the new wording was applied to a probe and exported.
  Two limits measured while doing so are in the wording: `MEANS` in the imported file is copied for a fixed number, text or truth value, and not for a record or enum value of an imported type; and a function defined in the exported file and called with one shape of argument loses the argument (`D-PARAM-AS-INPUT`), a computed field's call included, so the advice puts making the result an input first.
  (The second limit ended on 2027-01-01: such a function is a function in the model and gets its argument, #1619.)
- The note for an imported `ASSUME`'s default that the model does not name now says "that ASSUME", since the model can name something else that way.
- Found, and not built, because each is more `ASSUME` handling than N550 authorised; pending Meng's review:
  Catala lowers an imported `ASSUME` that takes inputs as a plain scalar `input` and drops the call's arguments, with no note and exit 0 (the same on `unstable`);
  DMN does not refuse an imported assumed function passed to a local decision's function-typed `GIVEN`, and the model drops it: the receiving decision is written as L4 text with a Blocking note, its inputs become global (`D-PARAM-AS-INPUT`), and no note names the `ASSUME` (the same on `unstable`);
  an imported `ASSUME` read only through an imported function or constant refuses nothing and gets no `D-TYPICALLY`, only the Blocking note on the L4 text that calls it (item 18);
  Catala lowers an imported `ASSUME` read by a full name beside a local `GIVEN` of its short name as two inputs of one name, which `catala typecheck` 1.3.0 rejected in the review (the same on `unstable`).
- Left as it is: Catala notes a dropped field default for a record an imported `ASSUME` is typed by, even when the exported rule never reads it. It over-reports.

**Choices W9 made where T5 leaves one** (assumed, not ruled; unless it says otherwise, each was decided by Claude overnight 2026-10-03 and awaits Meng's review; the commits that make them say so in their subject lines, except the yscript commit, item 9, which is T5b's own scope):

1. **Blawx prints a loss by severity.** The middle end's report holds `R-TYPICALLY` (Lossy), `R-SORT` (Lossy at three sites, Advisory at two), and `R-DNF` and `R-DIRECTIVE` (Advisory). The CLI prints a note when its severity is Blocking or Lossy, and leaves Advisory out (the commit "blawx: print a loss by severity, not by code (advisor's D1)", the advisor's D1, decided by Claude overnight 2026-10-03). Over 765 `.l4` files (examples, libraries, the CLI fixtures, `doc/`) the stderr and exit code of `l4 export blawx` are identical to what a filter on the code prints, because nothing in the tree raises a Lossy note other than `R-TYPICALLY` through Blawx: the difference is prospective, and the next Lossy note will be loud by default. Alternatives: print only `R-TYPICALLY` (the first choice, which leaves the three Lossy `R-SORT` sites silent on every user channel); or print every note, Advisory included, which adds the Advisory `R-SORT` lines to exports like `relational/assumed.l4` (the relational goldens carry four).
2. **Blawx puts the note on stderr and in the `.pl` header, and leaves the `.blawx` YAML alone.** The YAML is an import-shaped fixture stream with no header, and byte-stable goldens depend on it. Alternative: stderr only.
3. **DMN, dmn-md and BPMN report a default at Lossy severity.** Alternatives: Advisory (what is lost is a presumption, not a decision), which `--fail-on=lossy` would not trip; or Blocking, which would trip on every realistic export.
4. **DMN reports every defaulted record field of every `DECLARE`, read or not,** because the model carries an `itemDefinition` for every record, and a field of an imported record when an emitted decision reads it (the model has no `itemDefinition` for it, so "read" is the only test that exists). Alternative: only records an emitted decision reads.
5. **dmn-md shares DMN's `D-TYPICALLY` code and notes** instead of a `D-MD-` code of its own, since the loss is of the source's presumption and not of anything dmnmd lacks. Alternative: a separate code.
6. **BPMN reports what the process loses, by the rule in item 15:** the drawn rule's own `GIVEN` defaults, the section `GIVEN`s and `ASSUME`s its body reads through any rule it reaches (imports included), and every defaulted field of a record or sum type it handles, and nothing else. Alternative: every default in the module, which would report an unrelated rule's inputs.
7. **OpenFisca refuses** a default on the subject, on `period`, on a `LIST OF` field or `GIVEN` other than `EMPTY` (nothing to attach it to; items 12 and 14), on the field of a sum type's constructor (item 16), and two exported decisions that give one input different defaults (one variable, one default; "different" means different in OpenFisca, item 13). Alternative for the last: take the first and say nothing, which would make the other decision answer wrongly.
8. **(The `ASSUME` arm is superseded by N550, 2026-12-04, above: it is only noted. The section `GIVEN` arm stays assumed.)** **Catala maps a section `GIVEN`'s and an `ASSUME`'s default to a `context` with an in-scope default,** as R10 does for a rule's own `GIVEN`, and drops a record field's, and a constructor's field's, with a note. The `ASSUME` arm is ahead of W6: L4 itself does not yet honour an `ASSUME`'s default (§2, p6), so until it does a Catala caller can take a default that no `#EVAL` can. Alternative: note it and keep `input`.
9. **yscript refuses only an input the exported rule reads.** T5b says "reads"; the alternative, refusing any module that has such a default anywhere, would reject modules whose export is unaffected.
10. **Relational note wording.** The `R-TYPICALLY` note on a section `GIVEN` used to say "a TYPICALLY default on an ASSUME"; it now names the kind ("the section GIVEN `days allowed` carries TYPICALLY 28, which is dropped: …"). `jl4/examples/relational/expected/assumed-nullary` moved by exactly that line.

11. **Superseded by item 15.** The rule recorded here (a field counts when the drawn rule's body names it) is replaced; the number is kept so that citations of it still resolve.
12. **OpenFisca accepts `TYPICALLY EMPTY` on a `LIST OF` field and refuses any other default there.** (The commit "openfisca: make the refusal of a default on a LIST OF field real, and let EMPTY through", decided by Claude overnight 2026-10-03.) The refusal of a list-field default that the doc and item 7 claimed was dead code, so every such default was silently accepted; it now runs. `EMPTY` is what a role nobody fills already is, so it changes nothing and a module that exported before still exports byte-identically. Alternatives: refuse `EMPTY` too, as the doc said; or keep accepting every list default, which loses the one W7 will add.
13. **Two OpenFisca decisions' defaults are different only when the variable would differ in OpenFisca.** (The commit "openfisca: call two decisions' defaults different only when OpenFisca's variable would differ", decided by Claude overnight 2026-10-03.) A decision that writes no `TYPICALLY` gets OpenFisca's own default for the type, so `TYPICALLY 0`, `FALSE`, `""` and an enum's first member against none are no disagreement and export as one variable, while `TYPICALLY 3`, `TRUE` or a later member against none are refused. Before, `0` and `FALSE` against none were refused and an enum's first member was accepted, which was inconsistent. This turns two refusals into exports, so it is not the louder choice. Alternative: refuse every default against none.
14. **(Not carried by the re-build: `unstable` refuses a `LIST OF NUMBER` `GIVEN` for its type, default or not.)** **OpenFisca accepts `TYPICALLY EMPTY` on a `LIST OF` `GIVEN` and refuses any other default there.** (A commit of the first build, "openfisca: treat TYPICALLY EMPTY on a LIST OF GIVEN like one on a LIST OF field", decided by Claude overnight 2026-10-03.) The twin of item 12. `GIVEN xs IS A LIST OF NUMBER TYPICALLY EMPTY` exported on `unstable` (as a float input) and was refused here as an unbound reference, the wrong reason. `EMPTY` is accepted and the output is byte-identical to the module without it; any other default is refused, naming the `GIVEN`. Alternative: refuse `EMPTY` here too.
15. **BPMN's `P-TYPICALLY`: a reached rule's `GIVEN` default is not reported (amended by item 17), and every defaulted field of a record the rule handles is.** (The commit "bpmn: adopt the advisor's D6, both arms", decided by Claude overnight 2026-10-03; the advisor's D6, adopted.) (a) A `HENCE` supplies every argument, so the source does not rely on the callee's default in this process, and the old note described a presumption that was not in play; what the process loses is the argument, which BPMN has never drawn (below, "Left for later"). The drawn rule's own `GIVEN` is still reported. (b) A field counts when its record, or the sum type whose constructor holds it, is named in the signature of the drawn rule or of any rule it reaches, or in the type of an `ASSUME` it reads, or is the type of a field of one of those; a helper may read a field by taking the record apart, which names no selector, and a condition is opaque text in the BPMN. The call graph is followed through imported rules. Cost: the record's other defaulted fields are reported too, an extra line in an opt-in report where the narrower rule gave a silent miss. Alternatives: item 11's rule (fields a body names), which missed both cases; or every default in the module.
16. **A constructor's field is a fifth place a default can sit, and docassemble prefills it.** (The commit "typically: a constructor's field is a fifth place a default can sit", decided by Claude overnight 2026-10-03.) `DECLARE Shape IS ONE OF Circle HAS radius IS A NUMBER TYPICALLY 1 ...` is accepted by the checker; the survey walked records only, and Catala, docassemble and DMN dropped it with exit 0. `DefaultOnConstructorField` is found by `moduleDefaultSites`; docassemble prefills the follow-up question (as for the other four places; by the re-build `unstable` already did), Catala notes it dropped, DMN and dmn-md report it (for a sum type the payload is not in the model at all, `D-SUMTYPE`), Blawx and BPMN report it, OpenFisca refuses the module, naming the field. Alternative for docassemble: note it as not pre-filled.
17. **BPMN reports a reached rule's `GIVEN` default when a call leaves the input to it.** (Decided by Claude 2026-12-04, pending Meng's review.) Item 15 (a) rested on "a call supplies every argument". Since W4 a named application may leave a defaulted input out; the checker writes the value in, marked, but BPMN prints a call as written, so ``PROVIDED `in time` WITH days IS d`` carried no trace of `grace`'s default (measured on the re-build before the change). It is now a `P-TYPICALLY`, for a helper in this file or an imported one; a call that supplies the argument owes nothing. Alternative: report a reached rule's `GIVEN` never.
18. **What N550's two changes were taken to mean.** (Decided by Claude 2026-12-04, pending Meng's review.) For Catala, an `ASSUME` the author wrote, in the exported file or a non-library file it imports, is noted once per exported decision that reads it; the note is on standard error and in the notes block, as a dropped record-field default is, and the export exits 0, because Catala has no fidelity report and no `--fail-on`. For DMN, "cannot declare" is every imported `ASSUME` of a value or a function, since free terms are collected from the exported module only; "would emit a reference" is that a definition lowered here reads it and a raw-L4 text of that definition's own logic names it (no imported value renders as FEEL, so raw L4 is the only way one gets in; narrowed 2026-12-05, see "What the re-build's review changed"), so a definition left out of the model, an unused `WHERE` binding in a decision written as FEEL, and the computed field of a record nothing uses refuse nothing, and nor does a function or constant of the imported file that reads it (the model then names that function or constant, which is refused where it is written, #1102). The refusal tells the author to read the value under a new name, from a section `GIVEN` or a rule's `GIVEN` (for a computed field, a section `GIVEN` or a new stored field of its record), or to replace a fixed number, text or truth value with `MEANS` in the imported file; for an `ASSUME` that takes arguments, to make the call's result an input or to write the calculation in its place, and it says what happens to a function defined instead where `D-PARAM-AS-INPUT` is reported (reworded 2026-12-05, same section). An `ASSUME`d type and an imported section `GIVEN` are left as they were. Both DMN targets refuse, though dmnmd would have left some such decisions out with a marker. BPMN, which lowers the same graph for its names only, is unchanged.

**What the W9 review changed (2026-10-03, second builder).** Each finding was probed again on a fresh build before it was acted on.

- F1 (a default read through an `IMPORT` was dropped by DMN, dmn-md and BPMN without a note; canon's `sg-isa.l4` was an instance): fixed in the commit "dmn, dmn-md, bpmn: report a TYPICALLY the export reads through an IMPORT". `importedDefaultSites` collects the imports' sites and `describeSite` names the module. The first builder's differential covered files that mention `TYPICALLY` and so could not see an importer.
- F2 (the note said KIE reports a model error for an omitted record component; measured: it answers `null` and reports `SUCCEEDED`): fixed in the commit "dmn: say what both engines do with a record component left out", with the engine legs that pin it. F9, a comment saying "three notes" for four, in the same commit.
- F4 with the advisor's D6 (BPMN dropped a defaulted field its condition reads): fixed in the commit "bpmn: report a defaulted record field the drawn rule's condition names" (item 11).
- F5 (a default that names another input would have been misclassified as a constructor by OpenFisca): fixed in the commit "openfisca: lower a default that names another input as an expression, not as a constructor".
- F3 (the `LIST OF` refusal was dead code): fixed in the commit "openfisca: make the refusal of a default on a LIST OF field real, and let EMPTY through" (item 12).
- F6 (OpenFisca's default-versus-none check was inconsistent): fixed in the commit "openfisca: call two decisions' defaults different only when OpenFisca's variable would differ" (item 13). The other half of F6, that `MAYBE ... TYPICALLY NOTHING` on a field the rules never read refuses the whole module, is the ruled behaviour and was already loud; the doc now says it applies to unread fields too.
- F7 (decision 8 maps an `ASSUME`'s default to a Catala `context` ahead of W6) is kept as item 8: T2 rules that an `ASSUME`'s default is honoured, R10 already accepted the same "more permissive artifact, disclosed" divergence for a rule `GIVEN`, and the advisor agrees. It remains the one overnight choice that makes an artifact more permissive than L4's own `#EVAL` is today, and is listed for Meng for that reason.
- F8 (DMN emits a FEEL reference to an undeclared name for an imported `ASSUME`): not W9's, deferred (below).
- Decisions 1 to 5 and 8 to 10 were kept as the advisor agreed; decision 7 was kept, with "different" now stated as in item 13, and decision 6 was amended (item 11).
- The differential was re-run over every file that mentions `TYPICALLY` or imports one that does (59 files, all eight formats, 472 pairs, the build before the review against the build after). 430 pairs are identical and 42 differ, every difference in a fidelity report or refusal message on standard error: no document on standard output and no exit code moved. Three canon DMN exports (`sg-isa`, `sg-csp`, `sg-childcare-leave`) gained a `D-TYPICALLY` for an imported field they read.
- A correction to the message of the commit "openfisca: call two decisions' defaults different only when OpenFisca's variable would differ": it says "five unit cases" and "three of the unit cases failed before the change". It is two unit cases (several assertions each), and both failed before.

**What the third review changed (2026-10-03).** Each finding was probed again on a fresh build before it was acted on; the advisor's recommendations on the ten decisions are folded in below.

- R1 (OpenFisca drops the arguments of a call to another exported decision, so the callee's default now stands in for the argument the caller wrote: L4 gives 50, real `openfisca-core` 30, both exit 0): reproduced; the lowering is unchanged by W9 and the wrong answer is older (0.0 on `unstable`). Disclosed on `doc/exports/openfisca.md` and `L4-OPENFISCA.md` (the commit "docs: say what a docassemble refusal and an OpenFisca call really do, and mend a code span"); the behaviour is left (below).
- R2 (a constructor's field is a fifth place): fixed in the commit "typically: a constructor's field is a fifth place a default can sit" (item 16). The exports README's "none of them drops it quietly" is true of it now.
- R3 and R4 (BPMN misses a field read by destructuring or through an imported helper; BPMN reports a reached rule's `GIVEN` when the source supplied the argument) with the advisor's D6: fixed in the commit "bpmn: adopt the advisor's D6, both arms" (item 15).
- R5 (the `D-TYPICALLY` note for an imported `ASSUME` described an `inputData` the model does not contain): fixed in the commit "dmn: say what is true about an imported ASSUME no decision can be given". Remeasured with fresh class directories: Camunda 8.7.6 answers 160 with the name supplied and null without it; KIE 8.44.0.Final refuses to load the model either way. The underlying defect, F8, is still open.
- R6 (docassemble "skipped with a blocking note"): the binary refuses the whole module for any default it cannot pre-fill, whichever export carries it; the docs said otherwise and are corrected (the commit "docs: say what a docassemble refusal and an OpenFisca call really do, and mend a code span").
- R7 (two OpenFisca refusals gave misleading reasons): `TYPICALLY EMPTY` on a `LIST OF` `GIVEN` is accepted (a commit of the first build, "openfisca: treat TYPICALLY EMPTY on a LIST OF GIVEN like one on a LIST OF field", item 14); a string default on a synonym of `STRING` is still refused, and now says the type is the cause (a commit of the first build, "openfisca: say that the type is the cause when a default is refused on a type the export does not recognise"). A field of a synonym type cannot reach it: the checker refuses that default first. (Re-build: neither is carried. `unstable` refuses a `LIST OF NUMBER` `GIVEN` for its type, default or not (item 14), and it expands synonyms, so a string default on a synonym of `STRING` is written as the variable's `default_value`; a unit case pins that.)
- R8 (no executed test for the Catala `context` mapping): `etc/validate-catala.mjs` appends `jl4/examples/catala/tests/defaults.catala_en` to a staged copy of the golden (the commit "catala: give the context mapping of a section GIVEN and an ASSUME an executed test"). Six tests pass; a wrong expected value fails; the pre-W9 mapping fails to typecheck.
- R9 (a garbled paragraph in `dmn-bpmn.md`) and R10 (a test name that claimed an enum default on a field): fixed in the commit "docs: say what a docassemble refusal and an OpenFisca call really do, and mend a code span". R10's other two nits are item 1 (now by severity) and decision 8, which stays listed for Meng.
- Advisor D1: adopted (item 1, the commit "blawx: print a loss by severity, not by code (advisor's D1)"). D2, D3, D9, D10: kept as built. D4: kept, with the wording nit taken (a record component's note says "builds a `Config` without `timeout`", true whether or not a decision reads the record; the commit "dmn: say what is true about an imported ASSUME no decision can be given"). D5: kept (one code); the narrowing of the dmnmd copies is deferred (below). D6: adopted (item 15). D7: kept, with the `LIST OF` `GIVEN` case fixed (item 14) and the call-argument sentence added (R1). D8: kept, with the executed test added (R8).
- The differential over the whole TYPICALLY closure was re-run for the changes that touch more than one format; see the ledger.
- Two commit messages carry counts that were not checked against the run: the commit "bpmn: adopt the advisor's D6, both arms" says "six black-box and seven unit cases" (the net additions are four and seven; six black-box cases failed on the build before it), and the commit "typically: a constructor's field is a fifth place a default can sit" says "eleven unit cases" (it is nine, one per site and backend plus two controls).

**Left for later** (found by the review or the advisor, outside what T5 and T5b rule):

- **ANSWERED 2026-12-04 by N550 (above): DMN and dmn-md refuse.** The question was that `lowerModule` in `L4.Dmn.Lower` collects free terms only from the module being lowered, so an exported rule that read an `ASSUME` declared in an imported module got a FEEL reference to a name the model never declared, and exited 0 (with a Blocking note since #1102). What remains open is the wider case: a function, or a constant that is not closed, of an imported file is also named and not declared, with a Blocking note and exit 0 (#1102).
- The dmnmd report copies DMN's `D-TYPICALLY` notes filtered by DMN's own test, so it also names defaults of decisions dmnmd omits under `D-MD-NOLITERAL`. That over-reports, never under-reports; narrowing it to the inputs of drawn tables would make the report exact.
- What an engine does with a BKM parameter whose invocation leaves it out was not measured, so the note for one says nothing about an engine.
- OpenFisca dropped the arguments of a call to another exported decision (review R1; L4 50, OpenFisca 30). **Fixed on `unstable` since** (legalese/l4-ide#519): the export refuses a call that passes another input of an exported decision, naming the argument (checked on the re-build: exit 1).
- BPMN never draws the argument a `HENCE` passes to the rule it reaches, so a process loses it, and says nothing. It is older than `TYPICALLY`, and a note would fire for every `HENCE` that passes an argument.

Not done: `jl4-service` and the LSP read no exporter, so neither changed. Catala's existing note for a rule `GIVEN` still says "an L4 caller may not [omit it]", which is no longer true now that W3 and W4 have landed; it is pinned by `tests-cli` and by `tariff.catala_en`, and that change belongs to those items.

**T6. Where the "took its default" event shows.**
**RULED 2026-10-01.** Meng marked `accept` on bench card T6 at 09:52:52Z, with no note. The ruling, as printed on the card: A top-level `presumed` field on every service response and every `l4 batch` row, listing only the defaulted inputs _actually forced_ during that evaluation. Built from W8's event, after it lands. Specified once, shared with #526 §5 / TU-presume.
**AMENDED 2026-10-01**, by bench card T6b, which an independent skeptic reviewed before it was folded in. Meng ruled in chat at 10:20Z: _"These are my rulings prior to SEQUEL. Please fold in any additional recommendations due to SEQUEL."_ The amendment, as the card printed it: Section binders (and T2's `ASSUME … TYPICALLY`) are left absent and filled by discharge. Every other fill site, the service direct path (`Jl4.hs:448`, including via `:501`), batch's JSON decoder, W4's named sites and constructions, emits W8's event itself. The trace shows every event; `presumed` keeps only those whose binder or JSON path is part of the request. Tests omit a section binder, a rule `GIVEN` and a record field on both batch and service, and check each appears in `presumed`. #526 §5's wording is reconciled to "actually forced".
**Extended (proposed, not built), 2026-10-09.** A request may also assert a named derived node, and the answer lists the nodes whose asserted value was forced under `asserted`, beside `presumed`, by the same forcing rule; see `presumption-assertion/CONTRACT.md` §4.2 and `PRESUMPTION-SCENARIOS.md` §7 for the ruling behind it.
R8 already asks for it in every directive and trace output (`PROPS-REDTEAM-2026-09-03.md:376`); the service response's `reasoning` is sent only when a trace is requested (`Backend/Api.hs:210-214`), so the list is a field of its own.

_Reading used for W4 and W5 (decided by Claude overnight 2026-10-03, ruled by Meng 2026-10-11 as card O1, §4.2):_ T4b and T6b conflict for a default the rules take themselves, at a named site or a construction.
T4 says the "presuming _x_" mark is ALIBI's `presumed` list, and T4b says the mark "covers every default that took effect, wherever filled", which reads as listing it everywhere; T6b says `presumed` "keeps only those whose binder or JSON path is part of the request", and names W4's sites among the fill sites, which reads as leaving it out.
The build follows T4b and R8 in both modes: `presumed` is the only place the result can say it "rests on presumed _x_", and the `WITH rule:` prefix keeps such an entry from being read as an input a request could have supplied.
What the first build (2026-10-03) gave up under soft, as the review's probes measured it and #551's spec records it, not repeated here: a soft answer that took `rate TYPICALLY 3` inside the rules listed nothing for it (`presumed: []`), and a soft batch row answering `60` listed `cfg.timeout` although `30` of the 60 is a construction's default.
The listing is one clause in `requestPresumed` (the `FromNamedApp` case, `L4.EvaluateLazy`); a rule's own `JSONDECODE` is listed the same way, in both modes (O1 condition 3, DECODERRING).

---

## 6. What this spec does not do

It does not redesign `TYPICALLY`; R8 did that.
It does not specify three-valued evaluation; `UNKNOWN-EVALUATION-SPEC.md` does, and §5 T3–T4 are the seam between the two.
It does not touch the canon encodings; S3 is reported to canon, not fixed here.

---

## Appendix A. Probes

Run on 2026-10-01 with `l4` and `jl4-service` built from `f9a504b77` in `~/src/legalese/l4wt/typically-unify` and copied before use.
The service ran locally on port 18731 with an empty store, and each probe was deployed as its own bundle.
p1–p7 were first run on the 2026-09-28 installed `l4` and gave the same results.

| probe | source (abridged)                                                                                                                                   | call                                                                                                                                                | result                                                                                                                            |
| ----- | --------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| p1    | section `GIVEN rate TYPICALLY 3`; `doubled MEANS rate TIMES 2`                                                                                      | `#EVAL doubled`; `#EVAL doubled WITH rate IS 5`                                                                                                     | `6`; `10`                                                                                                                         |
| p2    | `GIVEN rate IS A NUMBER TYPICALLY 3, base IS A NUMBER`                                                                                              | `#EVAL scaled WITH base IS 10`                                                                                                                      | "you have not supplied these inputs: rate of type NUMBER"                                                                         |
| p3    | same, `rate` last                                                                                                                                   | `#EVAL scaled 10`                                                                                                                                   | "expects 2 inputs, but here it is given 1 input"                                                                                  |
| p4    | `DECLARE Config HAS timeout … TYPICALLY 30, retries …`                                                                                              | `Config WITH retries IS 2`                                                                                                                          | "you have not supplied these inputs: timeout of type NUMBER"                                                                      |
| p5    | section `GIVEN beta … TYPICALLY phi`, `phi MEANS 8`                                                                                                 | `l4 run`                                                                                                                                            | "The TYPICALLY value for `beta` must be a literal"                                                                                |
| p6    | `ASSUME person has capacity IS A BOOLEAN TYPICALLY TRUE`                                                                                            | `#EVAL ok`                                                                                                                                          | `` `person has capacity` `` (unevaluated), plus the deprecation warning                                                           |
| p7    | section `GIVEN has capacity … TYPICALLY TRUE`, exported                                                                                             | `#EVAL`; `l4 batch` with an empty row `[{}]`; with `false`                                                                                          | `TRUE`; "Missing required field 'has capacity'"; `false`                                                                          |
| p8    | rule `GIVEN has capacity … TYPICALLY TRUE, is adult`, exported                                                                                      | `l4 batch` with `{"is adult": true}`; `--validate-only`                                                                                             | "Missing required field"; `"status":"invalid"`                                                                                    |
| p10   | `DECLARE Colour IS ONE OF Red, Green`; field `colour IS A Colour TYPICALLY Red`                                                                     | `l4 check`                                                                                                                                          | "must be a literal" at the field, and "could not find a definition for the identifier Red"                                        |
| p12   | the same default on a rule `GIVEN`                                                                                                                  | `l4 check`                                                                                                                                          | clean                                                                                                                             |
| p13   | the same default on a section `GIVEN`                                                                                                               | `#EVAL isRed`                                                                                                                                       | `TRUE`                                                                                                                            |
| p14   | p8 as a service bundle                                                                                                                              | `POST …/evaluation` with `has capacity` absent; `null`; `{}`; `true`                                                                                | "missing required parameter"; the same; **`false`, SimpleResponse**; `true`                                                       |
| p14   |                                                                                                                                                     | `GET …/functions/may contract`                                                                                                                      | `"required": ["has capacity", "is adult"]`, no `default` key                                                                      |
| p15   | p7 plus a rule `GIVEN is adult`, as a service bundle                                                                                                | absent; `null`; `{}`; `true`                                                                                                                        | "ASSUME 'has capacity': missing required parameter"; the same; "could not find a definition for the identifier fromMaybe"; `true` |
| p31   | booleans `has criminal record`, `is resident`, `unused flag`; `` eligible MEANS `is resident` AND NOT `has criminal record` ``, as a service bundle | `is resident: true`, `has criminal record` absent, `unused flag: false`; the same with `unused flag: {}`; the same with `has criminal record: null` | "missing required parameter"; **`true`**; **`true`**                                                                              |

The heuristic behind §2.1 skips comment text, then assigns each `TYPICALLY` to the nearest preceding column-1 `ASSUME`, `DECLARE` or `GIVEN`, or to a section `GIVEN` when the `GIVEN` is indented on the line after a `§` heading.
It found no `TYPICALLY` it could not assign.
