# Red team: tools and boundaries (`tools`)

Proposal read: `specs/todo/SECTION-GIVEN-FACTORING-PROPOSAL.md` in `/Volumes/transcend/src/l4wt/section-given-factoring` (HEAD e9f22290b, on `origin/unstable` 5854b575c).
Current behaviour was probed only with `redteam/l4-snapshot`, with `JL4_LIBRARY_PATH` unset; `git -C <worktree> status --short` printed nothing after the probes, so no repository file was written.
Probe files are under `redteam/tools/` (`p1`…`p5`, `exports.jsonl`, `directive-reads.py`); paths below are relative to that folder unless they name a repository file.
Where I say what the proposal does, it is my reading of the rule I quote, not a measurement of the proposal, which is not built.
The "twins" are hand-threaded files run on today's binary: they use today's W4 named application as a stand-in for §3.2's rule that "the filled argument is written into the elaborated call … an ordinary named call".

## 1. Verdict

**WEAKENS**: every finding has a stated repair, but three claims of §3.1 and §4 fail as written: deleting the 0-ary `ASSUME` removes `l4 prove`'s only vehicle (tools-1), R-X3's end state does not "hold by construction" (tools-2), and the backends cannot take "an ordinary named call" (tools-3).

## 2. Findings, most severe first

### tools-1 — serious (nearly fatal to §4 as written), loud: `l4 prove` loses its vehicle

Claim: under §3.1 ("Not … directives (`#EVAL`, `#ASSERT` are uses, not definitions)") and §4 (delete "the 0-ary `ASSUME` placeholder … (`Desugar.hs:958`)"), a directive that names a section input bare has nothing bound to that name.
Layer 2 then says "if there is none, the use is a check error".
Witness: `l4 prove` treats a section `GIVEN` read by an `#ASSERT` as universally quantified (`jl4/app/L4/Cli/Prove.hs:1-44`, `:455-490`).
16 of the 17 fixtures in `jl4/tests-cli/fixtures/prove/` declare a section `GIVEN`, and none of them carries a `TYPICALLY`.
A heuristic count over those fixtures (`directive-reads.py`) found a directive naming a section input bare in 15 of them, e.g. `numbers.l4:15` `#ASSERT x GREATER THAN 5 IMPLIES x GREATER THAN 3`.
`l4-snapshot prove numbers.l4` today: 3 proved, 2 refuted, 1 decided (z3 4.16.0).
The user documentation teaches the idiom: `doc/concepts/reviewing/proving-assertions.md:13`, "you can write the assertion about _any_ price instead, by making the price a section `GIVEN`".
The same count over the 122 corpus files with a section `GIVEN` (`sg-files.txt`) found 17 more, among them `ok/assert-raises.l4:15` `#ASSERT x EQUALS 1`.
In every hit the input had no `TYPICALLY`.
The count is heuristic: it matches spellings and excludes names written as a `WITH` label.
§8.3's twin rule ("every section input written as an ordinary `GIVEN`") has no twin for a directive, because a directive has no `GIVEN`, so the acceptance bar is silent on all of these files.
Cheapest repair: let factoring reach directives as abstractions.
A directive under a section that has inputs would then mean "for every value of those inputs" to `l4 prove`, and "needs a value" to `l4 run`, which is today's output (`ok/section-given-import-operand-unset.l4`'s golden: "I could not continue evaluating, because I needed to know the value of dflt but it is an assumed term").
That keeps the 0-ary `ASSUME`'s meaning for directives only, so §4's deletion of it must be narrowed.

### tools-2 — serious, silent: R-X3 is not delivered at the `IMPORT` boundary; a request's value is dropped

Claim (§3.1): "Because the input is in the type, it crosses `IMPORT` with the rule: R-X3's accepted end state ('the caller's value reaches the binder') holds by construction".
My reading of §3.2 says otherwise for the shape R-X3 was ruled on.
§3.2 says "No upward inference … A caller never acquires an input because a callee needs one", and its precedence puts "`TYPICALLY`" third.
So in `not-ok/import/export-refused.l4` the importer's `@export` `cost of` takes only `amount`, and the library's `TYPICALLY 0.05` fills `the rate` at check time.
`chain-refused.l4` (A→B→C) is the same, one module further away.
Today both refuse loudly: `l4-snapshot check export-refused.l4` and `batch chain-refused.l4` each give `check/implicit-crosses-import`, exit 1.
Twin `p1/hand.l4` (library `p1/lib.l4`, its rate an ordinary input with `TYPICALLY 0.05`), run as `l4-snapshot batch hand.l4 -i rows.json`:

| row                             | result | status  | `presumed`                              |
| ------------------------------- | ------ | ------- | --------------------------------------- |
| `{"amount":100}`                | 5      | success | ``WITH `scaled by the rate`: the rate`` |
| `{"amount":100,"the rate":0.5}` | 5      | success | the same                                |
| `{"amount":100,"zzz":1}`        | 5      | success | the same                                |

All three rows are identical with `--presumption hard`.
The supplied 0.5 is ignored with no diagnostic; only the `presumed` array hints at it.
The cause of the silence in batch, which is what I measured, is `jl4/app/L4/Cli/Batch.hs:705-723`: a key matching no input is refused only when `tookDefault`, that is, when some input of the export itself took its default.
The service has the same rule, by code reading only (unrun): `jl4-service/src/Backend/Jl4.hs:810-816`, "Where no default is taken, an unknown argument is ignored as before".
The compatibility gate cannot see it either, because a library that adds or changes such a default leaves the importer's schema unchanged.
`jl4-service/src/Compatibility.hs:13-17` treats removing an input or making it required as breaking, and `:32-33` says "A changed default is NOT breaking".
The request's value never reaches the binder, so R-X3's end state is not met; what the proposal removes is the refusal, not the hazard it guarded.
Cheapest repair has three parts:

- (a) refuse unknown request arguments unconditionally in batch and the service;
- (b) make it a check error when, at an `@export` or across an `IMPORT`, a callee's keyword-only input is filled from `TYPICALLY`, unless the author writes `WITH`;
- (c) re-rule R-X3 as "loud, or explicitly threaded".

### tools-3 — serious; loud in four backends, silent in DMN's advisories and possibly in WASM: named fills break the backends

Claim (§3.2): "The evaluator, the backends and the printers see an ordinary named call".
Witness `p2/` has three variants:

- `sgX.l4`, today's section `GIVEN`;
- `twinX.l4`, every input an ordinary `GIVEN` and every call written `WITH`, which is the proposal's elaboration as I read it;
- `twinposX.l4`, the same calls written positionally.

| backend                                                                | `sgX` (today)                                                              | `twinX` (named fills)                                                                                  | `twinposX` (positional)                                  |
| ---------------------------------------------------------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ | -------------------------------------------------------- |
| DMN (`sg`/`twin`/`twinpos`, the same files without the `@export` line) | 0 blocking, 2 advisory                                                     | 2 blocking `D-NONFEELINPUT`, `D-NONFEELOUTPUT` ("is L4 source, not FEEL … NO DMN engine can evaluate") | 0 blocking, 2 `D-PARAM-AS-INPUT` advisories              |
| Catala                                                                 | exit 1, "ASSUMEd input … only readable inside an @export decision's scope" | exit 1, "named-argument application of `the lesser` is only supported for record construction"         | exit 0                                                   |
| OpenFisca                                                              | exit 1                                                                     | exit 1, "unsupported construct for OpenFisca: named-argument application"                              | exit 1, helper not inlined (independent of the proposal) |
| Docassemble                                                            | exit 0                                                                     | exit 1, "named-argument application is not supported in v1"                                            | exit 0                                                   |
| Blawx                                                                  | exit 1                                                                     | exit 1, "a named-argument application is admitted only as a query input"                               | exit 1, R7 literal gate (independent)                    |

The DMN information requirements are 3 for `sg.dmn` and 5 for `twin.dmn` and `twinpos.dmn`.
The two extra `D-PARAM-AS-INPUT` notes read "those decisions can no longer be applied twice to different subjects within this model".
Exit codes are 0 in the advisory cases, so that part is silent.
WASM is code-reading only and unrun, because no snapshot covers it.
`jl4-mlir/src/L4/MLIR/Lower.hs:2097` sends every `AppNamed` to `lowerRecordConstruction` (`:3104-3121`).
For a callee that is not a record, `lookupRecordFields` is `Nothing`, every argument is stored at slot 0 (`Map.findWithDefault 0`), and the rule is never called: a silent miscompile.
I found no guard upstream in `jl4-mlir/src/L4/MLIR/Pipeline.hs`.
Today's hand-written `WITH` calls of a rule take the same path; the proposal would make every fill one.
A `jl4-mlir-test` fixture with a named call of a rule would settle it.
Cheapest repair: layer 2 elaborates a fill into a positional `App`, carrying a fill mark, before any backend sees it.
`Machine.hs:3053-3056` already turns an ordered `AppNamed` into a positional `App`, so the evaluator is unaffected.
`jl4-mlir/src/L4/MLIR/Schema.hs:1851` (`AppNamed{} -> Just "AppNamed"`) is only a trace tag in `exprDisambiguator`, not a refusal, so it does not make the WASM path loud.

### tools-4 — serious, silent: §8.3's parity bar cannot see where the changes are

§8.3 compares each section-`GIVEN` fixture with "a hand-threaded twin" by `Result:` blocks.
That is the proposal against its own elaboration, on `#EVAL` output only.
It cannot see export schemas, `l4 batch`, `jl4-service` or backends, which is where tools-2, tools-3, tools-5, tools-6 and tools-7 live.
Witness `p3/`: for the row `{"amount":100,"the rate":0.5}`, today's file gives 101 and the twin gives 11, so a parity test built on the twin would pass while the answer changes.
Cheapest repair: add three checks to §8:

- a today-against-proposal differential of `Result:` blocks over the current goldens, listing every change;
- a schema diff per `@export` (`l4 batch --validate-only`);
- the backend exit-code matrix above, re-run.

### tools-5 — serious, silent; the witness is constructed, with 0 corpus instances: an export outside the section, and T4's reach

The mechanism of tools-2, within one module.
`p3/today.l4` defines `scaled` and `fee on` under `§ Rates` with `GIVEN the rate … TYPICALLY 0.05`, and `@export cost of` under `§ Front door`.
`p3/twin.l4` is its hand-threaded twin.

| run                         | `{"amount":100}`                                                                             | `{"amount":100,"the rate":0.5}` |
| --------------------------- | -------------------------------------------------------------------------------------------- | ------------------------------- |
| today, soft                 | 11, `presumed: ["the rate"]`                                                                 | 101                             |
| today, `--presumption hard` | error: "Missing required field 'the rate' … presumption is hard, so the default is not used" | (not reached)                   |
| twin, soft                  | 11                                                                                           | 11                              |
| twin, hard                  | 11, success                                                                                  | 11, success                     |

T4b's switch "withdraws a default only where a request can supply its value (T4b): a section `GIVEN` at the root, and a field of the request's own decode" (`jl4-core/src/L4/EvaluateLazy.hs:127-137`).
A check-time fill is registered as presumed with origin `FromNamedApp` (`Machine.hs:3015-3026`), which that switch does not withdraw.
Scope: 0 of the 21 corpus exports I measured read a section input outside their own ancestors (`exports.jsonl`), so no current answer changes; the change is to what such an export would mean.
Cheapest repair: tools-2(b) applied within the module, and a re-ruling of T4b over marked `TYPICALLY` fills.

### tools-6 — serious, loud: F4 meets function-typed inputs and R(f)

`ok/assume-as-given.l4:9` declares `` `is authorized` IS A FUNCTION FROM NUMBER TO BOOLEAN -- function-typed ones are skipped (per design decision) ``.
Under factoring, each of the four exports under `§ Environment` gets it as an ordinary `GIVEN`.
Probe `p5/twin.l4` (an `@export` with an unread function-typed `GIVEN`) gives `check/export-function-input`, "Function type inputs are not supported for @export", exit 1.
If F4 is "demanded" or "optional", all four exports are refused.
If F4 is "dropped", all four survive, because none of them reads it: `check auth` (`:33`), the one rule that does, is not exported, and `exported auth check` `MEANS TRUE` (`:35-36`).
The file's own comment (`:28-30`) says an export that does read a function-typed section input "is rejected at typecheck" today too, so that refusal is not new.
In `catala/export-chain.l4`, `the base` reads no section input.
Today `#EVAL the base 5` gives 10, and `#EVAL the top 5` stops on "`the levy rate` … but it is an assumed term".
Under "demanded", `the base`'s `#EVAL` becomes a check error, and the Catala golden `examples/catala/expected/export-chain.catala_en` (`jl4/tests-cli/CliTest/Catala.hs:142`) changes.
"Dropped" needs to know what a rule reads transitively, which is R(f).
That contradicts §3.2's "This also retires the read-set `R(f)` as a semantic notion"; R(f) survives as an export-time analysis.
6 of 21 corpus exports have ancestor inputs they never read (`exports.jsonl`; "unread" there means "absent from today's `--validate-only` schema", which would also count a skipped function-typed input that is read, though none of the 21 is such a case), for example `assume-as-given.l4`'s `is warm`, which never reads `humidity` or `is authorized`.
The 22nd export, `implicit-assume-test.l4`'s `exceeds threshold`, failed to parse in my script and is not counted.
`regcf-wizard.l4`, the example the brief named, is now `jl4/examples/canon/us/regcf/regcf-wizard.l4` and declares no section `GIVEN` at all, so F4 leaves it unchanged.
Cheapest repair: F4 = dropped, with R(f) kept as an export-only analysis; under any other F4 option, the function-typed skip must also be kept for factored inputs.

### tools-7 — serious, loud: two of §8.3's five `legal/` files read inputs from a sibling section

§3.1: "Every value definition in the section and below".
`legal/british-citizen-act.l4` declares `mother of`, `father of` and four other inputs under `§§ Assumptions` (lines 3-9).
It reads them in the sibling `§§ Expanded version` and later siblings (first read at line 114, `` `is born in the United Kingdom after commencement` p ``, and on to line 154).
`legal/promissory-note.l4` declares `NaN` and `NO_COLLATERAL` under `§§ Type Definitions` of `§ Promissory Appendix` (lines 225-227).
It reads `NO_COLLATERAL` at line 15 under `§ Promissory Note` and `NaN` at line 300 under the sibling `§§ Useful Functions`.
Both files check today (`l4-snapshot check` prints "Check succeeded."); `ok/section-given-across-sections.l4` is the fixture of today's cross-section read.
By my reading those readers get no input and the names are unbound, so the files fail check.
Repair: hoist each `GIVEN` to the common ancestor heading, a mechanical edit per file, and say in §3.1 that sibling reads are withdrawn.
This is outside my angle, so it may duplicate another teammate's finding.

### tools-8 — serious, silent: the document renderer loses "taken as given", and NLG gains noise

`l4-snapshot render --format text` on the three variants of `p2`:

- `sgX`: "§ 1 Interpretation / The following are taken as given: 1. Annual income. 2. Net worth."
- `twinX`: no Interpretation section, and "If the lesser where annual income is annual income and net worth is net worth is less than 124,000".
- `twinposX`: "If the lesser for annual income and net worth is less than 124,000".

All exit 0.
`jl4-core/src/L4/Export/Document.hs:300` and `:942-947` find section inputs through the section's `GIVEN`, which factoring removes.
Cheapest repair: two marks that this renderer, NLG (`Nlg.hs:978-983`, "by default") and the printer (`Print.hs:1048-1061`) already have a precedent for in W4's `DefaultFill`:

- a `FactoredFrom` mark on each copied `GIVEN`;
- a fill mark these consumers drop.

### tools-9 — minor; loud or harmless, depending on F5: printer, round-trip and `l4 batch`

`Print.hs:921-950` prints the section `GIVEN` and suppresses its elaborations through `isSectionBinderElaboration`.
`l4 batch` prints the module and checks it again (`jl4/app/L4/Cli/Batch.hs:357-361`).
If per-rule copies are printed beside the section `GIVEN`, the re-check sees each rule restating a section input.
Under R2 as ruled (F5 = error), that fails every section-`GIVEN` module run through `l4 batch`; if restatement is idempotent, it is harmless.
A fill printed as `WITH` re-parses, since every input has a name, but it is not the text the author wrote.
The proposal also inverts a written design choice, `EvaluateLazy.hs:1131-1135`: "Doing it here rather than in 'L4.TypeCheck' keeps the module the LSP hovers over, the printers re-emit and the backends lower exactly the module the author wrote."
tools-3, tools-8 and this finding are the cost of that inversion.
Repair: F5 = idempotent, or a `FactoredFrom` mark the printer skips.

### tools-10 — minor, silent: identity of the factored copies

`jl4-core/src/L4/Viz/AtomKey.hs:165-180` numbers section binders so that visualiser ids are stable ("renaming a section heading … moves no id unless two binders share a name across sections").
One binder per rule instead of one per section changes those ids, and `Document.hs` keys on the `Unique`.
Repair: copies carry `FactoredFrom` with the section binder's `Unique`.

### tools-11 — minor, silent: a refusal to guess between shadowed inputs becomes a guess

`p4/today.l4`: a rule in a child `§§` redeclares `applicable rate` and calls a parent-section rule that reads the parent's.
Today this gives `check/ambiguous-root-binders`: "whichever one you supplied, the other would fall back to its own default".
The only fixture is `not-ok/tc/section-given-root-ambiguous.l4`.
By my reading of §3.1 (the child "shadows the outer one") and §3.2 (a same-named section input of the caller fills), the child's input silently fills the parent's.
The twin `p4/twin.l4`, which writes that bridge explicitly, gives FALSE.
Repair: keep the error where a fill crosses a shadowing boundary.

### tools-12 — minor, neither loud nor silent (a missing capability): the IDE promise is new work

§3.2: "The IDE shows the fill (an inlay hint after the call, and hover on it saying where the value came from)".
`git grep -il inlayhint` matches only `jl4-wasm/app/Main.hi`, a tracked binary; jl4-lsp has no inlay-hint handler.
The code action `sectionGivenFix` (`jl4-lsp/src/LSP/L4/Actions.hs:730-760`) also has to change.

## 2b. Every consumer, one row each

"Proposal" is my reading of §3.1, §3.2 and §4.
"Needs the distinction back" asks whether the consumer must still tell a section input from a rule's own input, which factoring erases.

| consumer                      | today                                                                                              | under the proposal                                                             | what must change, and what is lost                                                                                                                                  | needs the distinction back?                                   |
| ----------------------------- | -------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- |
| evaluator                     | discharge at evaluation (`EvaluateLazy.hs:1138`), plus three workarounds (`Machine.hs:6086-6150`)  | ordinary calls; ordered `AppNamed` becomes positional (`Machine.hs:3053-3056`) | delete discharge and the workarounds; hard presumption no longer reaches fills (tools-5)                                                                            | yes: a mark on `TYPICALLY` fills, if T4b is to keep its reach |
| `l4 batch`                    | section `GIVEN`s supplied by `WITH` through `readSets` (`Batch.hs:340-361`); print and check again | inputs are ordinary `GIVEN`s                                                   | plumbing collapses; extra keys still ignored when no default was taken (`Batch.hs:705-723`, tools-2); print and check again needs F5 idempotent or a mark (tools-9) | no, if the printer skips the copies                           |
| `jl4-service`                 | `wrapperPlan` with three categories (`Jl4.hs:1005`); `inputDefaults`; `refuseUnknownArguments`     | two categories                                                                 | the same collapse; the same unknown-argument gap (code reading)                                                                                                     | no                                                            |
| export schema, R10            | no tier; `x-l4-tier` and `world` ruled, not built                                                  | one flat signature                                                             | 6 of 21 exports gain unread inputs unless F4 is "dropped" (tools-6)                                                                                                 | yes, to build R10's tier, through `FactoredFrom`              |
| compatibility gate            | removing or requiring an input breaks; a changed default does not (`Compatibility.hs:13-33`)       | unchanged                                                                      | cannot see a library's default capturing an importer (tools-2)                                                                                                      | no                                                            |
| LSP                           | hover over the module as written; `sectionGivenFix`                                                | hover shows the factored signature                                             | inlay hints are new work (tools-12)                                                                                                                                 | yes, for hover to say where an input came from                |
| DMN                           | 0 blocking on `sg`                                                                                 | 2 blocking on named fills                                                      | positional fills: 0 blocking, but 2 `D-PARAM-AS-INPUT` advisories (tools-3)                                                                                         | no                                                            |
| Catala                        | refuses ASSUMEd input in a helper                                                                  | refuses named application                                                      | positional fills: exit 0, a gain                                                                                                                                    | no                                                            |
| OpenFisca, Docassemble, Blawx | see tools-3's table                                                                                | refuse named application                                                       | positional fills needed                                                                                                                                             | no                                                            |
| MLIR / WASM                   | private discharge (`Lower.hs:686-713`)                                                             | every `AppNamed` lowered as a record (code reading, unrun)                     | positional fills needed, or a guard                                                                                                                                 | no                                                            |
| `l4 prove`                    | section `GIVEN` read by `#ASSERT` is quantified                                                    | directives are not factored, so the bare name is unbound                       | directives must be factored as abstractions (tools-1)                                                                                                               | yes: it is the very thing prove quantifies over               |
| NLG, `l4 render`              | "taken as given" section from the section's `GIVEN` (`Document.hs:300`, `:942-947`)                | section gone; "where X is X" prose                                             | `FactoredFrom` and a fill mark (tools-8)                                                                                                                            | yes                                                           |
| `prettyLayout`, round-trip    | prints the section `GIVEN`, suppresses elaborations (`Print.hs:921-950`)                           | per-rule copies and fills to print                                             | skip copies by a mark, or F5 idempotent (tools-9)                                                                                                                   | yes, or F5 idempotent                                         |
| cycle report                  | special case for negative-order supplies (`Cycles.hs:177`, `:2268`)                                | ordinary calls                                                                 | special case becomes dead                                                                                                                                           | no                                                            |
| visualiser ids                | one id per section binder (`Viz/AtomKey.hs:165-180`)                                               | one per rule                                                                   | ids shift (tools-10)                                                                                                                                                | yes, through `FactoredFrom`                                   |
| BPMN, Lts                     | not examined; their "discharg" hits are deontic discharge                                          |                                                                                |                                                                                                                                                                     |                                                               |

## 3. Forks

- **F1, sources: R2 as ruled.** Deciding reason: across `IMPORT`, "any name in scope" lets an importer's same-named `GIVEN` fill a library's input, an input the importer's author cannot see without hover. A library that adds an input later starts capturing it silently, and neither the schema nor `Compatibility.hs` notices (tools-2).
- **F2, sinks: section inputs only for now.** Deciding reason: every new sink is another named call, and named calls are what break the backends (tools-3).
- **F3: name and type.** Deciding reason: matching the type is the cheapest guard against capture by spelling (#982) that keeps the fill silent where it is right.
- **F4: dropped, and say that R(f) stays as an export-time analysis.** Deciding reason: "demanded" or "optional" put function-typed `is authorized` on every export of `ok/assume-as-given.l4`, and `check/export-function-input` refuses them (tools-6).
- **F5: idempotent.** Deciding reason: `l4 batch` prints and checks again (`Batch.hs:357-361`), and treating a restatement as an error turns every printed copy into a failure (tools-9).
- **F6: yes at the use, as proposed.** From my angle I have no measurement of a rule passed as a value through a backend, so I am unsure there; the elaborated form should be a lambda over the positional remainder, not a named application (tools-3).
- **F7: yes, and it is forced.** Deciding reason: inside a section, caller and callee both take the input, so if `TYPICALLY` beat scope, every inner call would ignore the caller's supplied value, and an export in the section that is supplied 0.5 would compute its inner calls at the default; this is my reading, unmeasured, and `ok/section-given-typically.l4` cannot show it, because its only multi-reader rule gives 0 at any rate.
- **F8 (outside the brief): only after fills are elaborated positionally.** Deciding reason: named-only makes every call an `AppNamed`, which today means Catala, OpenFisca, Docassemble and Blawx refuse every rule call, and DMN blocks (tools-3).

## 4. What I tried that the proposal survived

- With positional fills, Catala goes from exit 1 today (R10's refusal of an ASSUMEd input) to exit 0, and Docassemble stays at exit 0 (`p2`, `twinposX`): a gain.
- `l4 batch` and `jl4-service` would drop a category. `wrapperPlan` (`Jl4.hs:1005`) has three, namely GIVENs, section binders and ASSUMEs, and needs only two; `Batch.hs:340-361`'s `readSets`/`callSupplies` plumbing goes away.
- Check-time fills have a precedent consumers already handle: W4's `DefaultFill` is dropped by the printer (`Print.hs:1048-1061`), read as "by default" by NLG (`Nlg.hs:978-983`), and registered as presumed by the evaluator (`Machine.hs:3015-3026`).
- `honouredDefault` already treats a section default like a rule `GIVEN`'s (`Export.hs:74-112`).
- On redeploy the compatibility gate flags an input that is removed or newly required, so tools-2 affects only a library that changes under an importer, not the importer's own edits.
- `binder-refused.l4` (an importer reading a library's input bare) stays loud: by my reading the name is unbound in the importer.
- MLIR's private discharge `collectExportAssumeArgs` (`Lower.hs:686-713`) becomes dead code rather than wrong.
- `Cycles.hs`'s special case for supplies at a negative position (`:177`, `:2268`) becomes dead code.

## 5. Scalpel's carve, positions 54 and 54.5

The data is old: `graph.json` (`~/.claude/state/scalpel-45182bfb-scratch/flotilla/`, base 66c30f987) dates from 2026-10-12, and `carve-additions.json` from 2026-11-01.
Positions, with the size of the part written by hand:

- 53 `section-given`: 70 files, 5,080 lines;
- 54 `discharge`: 20 files, 1,312 lines;
- 55 `discharge-roots-imports`: 11 files, 878 lines;
- 56 `discharge-with`: 5 files, 123 lines.

Position 54.5, `typically-fill`, depends on positions 6 and 54: 85 files, +3426/-398.
It is merged PR #539, and it includes "the section-GIVEN half of #530, Discharge fillInDefault".
Under the proposal, 54, 55 and 56, and 54.5's section half, are code it deletes, so carving them onto `main` ships code with a known deletion date.
By `need` edges, 20 positions depend on 53 or 54: 54 itself and 19 later ones, 55, 56, 57, 58, 59, 64, 66, 67, 68 and 72 to 81.
Among them are `assume-deprecation` (58, 2,796 lines), `r5-field-opening` (59), and the `lts-*`, `state-graph-*`, `nlg-phrasebook` and `whose` positions.
I cannot tell from the graph which of those edges are semantic and which are only textual.
Counting every position, including those already on `main`, the dependency closure of 53 is 38 positions and 38,131 hand-written lines; that of 54 is 43 positions and 43,484 lines.
Scalpel's own count for 54, excluding what is already on `main`, is 29 positions and 35,387 lines (`a781323e…/scratchpad/fill/evidence.md`).
Recommendation: hold 54 to 56, and 54.5's section half, off `main` until the forks are ruled; R-X1 holds wave 3 until R-X2 and R-X3 are built, so it needs re-ruling together with R-X3.

## 6. Size and build order

Deleted:

- `Discharge.hs` (711 lines);
- about 65 lines of `Machine.hs:6086-6150`;
- the refusal in `Export.hs:735-790`;
- most of `Batch.hs:340-361` and of `wrapperPlan`.

The narrow grep (`sectionBinder|readSets|implicitReaders|ImplicitCrossesImport|SectionGivenElaboration|dischargeModule|L4.Discharge`) hits 19 Haskell files, 193 times.
Add about ten I read that have to change: the backends' named-application handling, MLIR, `Prove.hs` and `Prove/Lower.hs`, `Cycles.hs`, `CodeGen.hs`, NLG and the LSP's `Actions.hs`.
That makes about 30 files.
My order-of-magnitude estimate, sized by building none of it, is 3 to 5 thousand lines of Haskell touched, plus new inlay-hint support in the LSP.
On top come the migration of 122 corpus files and their goldens, the 17 prove fixtures, about 4 doc pages and the Catala expected output.

Build order:

1. The marks first: `FactoredFrom` on each copied `GIVEN`, and the source of each fill (`WITH`, scope or `TYPICALLY`).
2. Layer 1, with directives factored as abstractions (tools-1).
3. Layer 2, producing positional `App`s with fill marks (tools-3).
4. The F4 ruling and the export-boundary rules: unconditional refusal of unknown arguments, and an error for a `TYPICALLY` fill at an export or across an import (tools-2, tools-5).
5. Switch the evaluator and delete `Discharge` and the three workarounds, with T4b re-ruled over marked fills.
6. Collapse batch, service and the export plumbing.
7. Delete `ImplicitCrossesImport`, and only after step 4.
8. The renderer, NLG and printer read the marks (tools-8, tools-9).
9. LSP hover and inlay hints.
10. Corpus and docs, including the hoists in tools-7.
11. §8.3's parity check, plus the differential against today and the schema diff of tools-4.

## 7. Rulings to revisit

Tested against the new design, with the witness still holding:

- R-X3: its witness `export-refused.l4` still holds, because the request still cannot reach the binder (tools-2).
- T4/T4b: its witness, a missing field being an error under hard presumption, still holds, and check-time fills are out of the switch's reach (tools-5).

Not tested, but the design touches them:

- R-X1: depends on R-X3.
- The review-M1 behaviour in `Jl4.hs:810-816`, where an unknown argument is ignored when no default is taken.
- R10's `x-l4-tier` and `world`: ruled, but built nowhere, since they appear only in specs. Building them after factoring needs the `FactoredFrom` mark.
- R2: this is F5.
- The function-typed skip, `assume-as-given.l4:9`, "per design decision".
- The placement rationale at `EvaluateLazy.hs:1131-1135`, which the proposal inverts.

## 8. Not examined

- The WASM runtime: unrun.
- `jl4-service/src/Backend/CodeGen.hs`: headers only (`:172-272`).
- Hover, and `SemanticTokens.hs`.
- The norm log, `jl4-repl` and `jl4-websessions`.
- BPMN and Lts: their "discharg" hits are about deontic discharge, unrelated to section `GIVEN`.
