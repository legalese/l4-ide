# L4 → Catala: expressive-domain overlap and transpiler spec

Status, checked 2026-12-29 against `unstable` 3e958e4345: built: `l4 export catala FILE` (§4, §6, §8); the text below calls the command by its first name, `l4 catala`.
Not built: sets (`SET OF`), and rules named in a `WHERE` as rules of their own in Catala (they come out as a `let`).
The Catala tools (1.2.1) were run again on 2026-12-29, on the examples and on 120 random files, and agreed with L4.
`main` has no `l4 export`.
What is built, for a reader who starts from `main`: [Catala](../as-built/export-docassemble-catala-blawx.md#part-2-catala).
From here on: the design record. Where it differs from that page, the page is right.

_Status (older): **partly implemented.** Written 2026-08-16 on branch `mengwong/catala-bridge`; implementation
proceeds on `mengwong/catala-backend`. What exists as of 2026-08-16 (read out of the tree, not planned):
`jl4-core/src/L4/Catala/{IR,Lower,Emit,Equivalence}.hs` and the
`l4 catala FILE [-o FILE] [--boolean-only]` subcommand (now `l4 export catala`) in `jl4/app/L4/Cli/Catala.hs`, wired in
`jl4/app/Main.hs`. Lowering covers the §6 fragment (records, enums, `MAYBE`, lists,
`CONSIDER`/`BRANCH`/`IF`/`WHERE`, prelude combinators, R10 `TYPICALLY`, R11 elision, R3's `YMD`
subset) and rejects the rest with batched `LowerError`s. **R4 is live:** the exception ladder is the
primary emission, and every module that ships one also ships the equivalence apparatus that
re-checks it. **R7 is live:** each `#EVAL`/`#ASSERT` becomes a `#[test]` scope whose expected block
the CLI fills from L4's own evaluator. **R8 is live:** `§` headings, inert scaffolding, `@ref`
citations and `@desc` become the literate weave. **R9 is live:** `etc/validate-catala.mjs` runs
`catala typecheck` + `catala proof` + `clerk test` over the committed goldens and skips with one
line when no toolchain is present. Eight goldens under `jl4/examples/catala/expected/` — seven
exhibits plus the `--boolean-only` rendering of one of them, including the OpenFisca
`flat-tax`/`household` ports that P1's exit criterion names — have been run through catala 1.2.1:
`catala typecheck` green ×8, `catala proof` green ×8 (no overlapping exceptions), `clerk test`
60/60 green. **R3 is live in full:** the lenient `Date day month year` compiles through an emitted
day-granular helper (§8.3 addendum), agreeing with L4 on the roll-forward cases. **Not yet built:**
`SET OF` emulation (§4.7) and lambda-lifting of `WHERE` bindings (so a rule whose ladder shape hides
under a `WHERE` — Appendix A's `benefit amount` — still emits in Mode A).
§10's P1/P2/P3/P4 remain the sequencing; **P1 and P2 are met** on the exhibit corpus, P3 is met in
form (`statute.l4`) but not on a real statute, and P4 is untouched._

_Review round, 2026-08-16 (same day, second session). What review changed: (a) a working
`catala`/`clerk` 1.2.1 toolchain now exists on this machine, built from the cited checkout commit,
so Appendix A and the Mode B fragment are **executed**, not believed — the worked example
round-trips (L4 `1000` = Catala `1,000.0`) and a 7-point Mode A/B agreement grid passes; (b) six
citation repairs from an independent re-verification of all 18 [E] claims (none refuted in
substance); (c) new facts from a full-repo sweep — the implicitly-imported stdlib, the attribute
inventory, the JSON test mode — which amend R7, strengthen R3/R8, and add R11; (d) corpus
fragment-fit measurements (§10.1). No ruling flipped from the first draft; all remained PROPOSED
until sign-off._

_Rulings signed off, 2026-08-16 (same day): all eleven ANSWERED — R1–R3, R5–R11 as proposed; R4
reversed to Mode-B-primary with a hardened equivalence gate (§8.4). Implementation of P1/P2
commences on branch `mengwong/catala-backend`; this spec remains the owning document for the
rulings._

_Adversarial review round, 2026-08-16 (third session). What review changed, all in the same commit
as the fixes: (a) a new §6.1 records that L4's `AND`/`OR`/`IMPLIES` short-circuit and Catala's
`and`/`or` do not — the emitter now writes the conditional form, and a ladder whose later
conditions could raise falls back to Mode A; (b) §8.4 gains a "what the gate does not check"
paragraph, because the grid lifts the atoms to boolean inputs and so validates the ladder
\_construction_ rather than the emitted rule's text — the emitted prose now says so too; (c)
§8.4(b)'s promised `catala proof` pass is now actually run by the harness, with the two limits that
forced it to be partial written down; (d) §8.2's promised per-coercion note is now emitted; (e)
§8.3's day-granular helper for the lenient `Date` is now built and validated; (f) §8.7's promised
human-format companion block is now emitted; (g) §8.11 gains the whole-value comparison case the
field-read check did not cover; (h) §6's `SET OF` clause is corrected — it described a planned
state in the present tense. Seven `not-ok` fixtures under `jl4/examples/catala/not-ok/` pin the
shapes that used to compile to Catala saying something other than what the L4 says.\_

_Composition round, 2026-09-08 (smucclaw#958). What changed: (a) R1's scope/toplevel split has a
condition nobody had written down — Catala allows a scope call only inside a scope — and the
emitter did not check it, so a non-exported caller of an `@export`ed callee produced invalid Catala
at exit 0, silently. It is now a refusal at the call site (§8.1.1), at **two** emission sites, the
second of which (`fnRef1`, the combinator argument) had no context check at all. (b) The guard is a
new `cxInScope` flag rather than the existing `cxAssumeOK`, because an R7 `#[test]` scope may call a
scope but may not read an `ASSUME`; the four-way table is in §8.1.1. (c) Both `ASSUME` refusals said
"not from a toplevel helper" in a context where the caller is a test scope; corrected. (d) The
corpus contained **no** file with an `ASSUME` or a section `GIVEN` — so `collectAssumes`,
`assumeClosure` and the `ssAssumes` threading were untested by anything in the tree;
`export-chain.l4` and its golden now pin them, validated by the toolchain. (e) R9's harness gains
`CATALA_CHECK_REQUIRED` and, for the first time, a CI job and a paths filter (§8.9.1) — before this
round no filter in `pr-checks.yml` named Catala at all, and `jl4/examples/catala/**` matched
nothing whatever._

_Import-closure round, 2026-09-21. Two defects, both of which produced the wrong kind of output
rather than no output. (a) The lowering scanned only the module it was handed, so a `DECLARE` or a
`DECIDE` in an imported file was invisible to it and the refusal blamed the language — "type `R` is
outside the v1 Catala fragment (§6)" for an `R` declared next door. It now reads the whole import
closure, emits an imported declaration when the emitted code reaches it, and lowers an imported
helper as a toplevel; the stdlib contributes declarations only, because its functions are already
absorbed by R5 and R3 (§8.1.2, R1.2). Reading the closure creates one hazard of its own — two
modules declaring a type of the same name, which `l4 check` accepts and one flat Catala namespace
cannot hold — and that is refused, with a fixture, after a probe confirmed the silent output it
replaces. (b) R11's elision can empty a structure outright, and catala
1.2.1 has no spelling for that — it refuses a fieldless `declaration structure` and the value
`P { }`, measured before the fix rather than assumed — so a wholly-elided structure is now elided
itself, along with the fields of other structures that carry it, and naming or building one is a
refusal (§8.11 addendum, R11.1). Both defects are pinned by exhibits
(`jl4/examples/catala/{imports,all-string-record}.l4`) that the R9 harness runs through catala
1.2.1. The nine pre-existing goldens are byte-identical across the change._

_Directive-reachability round, 2026-09-21 (same day, follow-up). A third defect the corpus found on
the fixed binary: R1 rooted its reachability at the `@export`s alone, so a fixture value named only
in a `#EVAL`/`#ASSERT`'s arguments was never collected and the directive was dropped — only
literal-argument directives became test scopes, which costs a corpus every assertion that names its
test data (§8.1.3, R1.3). Fixing it surfaced a fourth defect in the same function: a skip note's
number counted emitted tests rather than directives, so the second and later skips were mislabelled
and then deduplicated out of existence. Both are pinned by `jl4/examples/catala/fixtures.l4`, whose
last two directives are skipped deliberately. Twelve goldens now: `catala typecheck` green ×12,
`catala proof` green ×12, `clerk test` 83/83; the eleven earlier goldens are byte-identical._

**One-line summary.** Just as an `@export`-annotated `DECIDE`/`MEANS` over a subject record is
exactly an OpenFisca variable, it is exactly a Catala scope; L4's helper functions are exactly
Catala's toplevel `declaration … depends on … equals` definitions — and because Catala's
non-default fragment is a total, first-order, recursion-free functional language over exact
rationals, the constitutive layer of L4 lands in it with **less** numeric distortion than it lands
in OpenFisca, while L4's regulative, temporal, and effect layers do not land in Catala at all.

**Evidence legend.** **[E]** = read out of the named file at the named commit, or executed.
**[U]** = believed true, not executed here. Catala facts were read from the checkout at
`/Volumes/transcend/src/catala`, commit `d37aca74` (2026-08-16; upstream master `fdf4ccd5` of 2026-07-30 plus one added `CLAUDE.md`). L4 facts
were read from `l4-ide` at `8af7d332` (`unstable`). R9's first deliverable is **done**: `catala`
and `clerk` 1.2.1 are built from that same commit via opam (OCaml 5.2.1 switch named `catala`;
binaries at `~/.opam/catala/bin`; recipe in §8.9) — so Appendix A and the Mode B fragment are now
**[E]**: `catala typecheck` green, `clerk test` green, values recorded below. The z3-backed
`catala-proof` plugin is a separate opam package (`catala-proof.opam`) and is installed the same
way when P4 needs it.

> **Correction, 2026-10-30 (updated 2026-12-02).**
> Wherever this spec says "catala 1.2.1" or "`catala`/`clerk` 1.2.1" it means Catala built from upstream commit `fdf4ccd5` (master of 2026-07-30, which reports itself as 1.2.1), not the 1.2.1 release tarball.
> `d37aca74`, the checkout commit named in the paragraph above, is `fdf4ccd5` plus one added `CLAUDE.md`.
> On the release, `catala typecheck` and `catala proof` pass on the twelve goldens and `clerk test` fails 41 of 83 tests, because the release's `catala interpret -F json` writes `0.25` and `500.0` where the goldens' `catala-test-cli` blocks hold `"1/4"` and `"500"`, and it crashes on a result that holds an enumerated value (the counts: legalese/l4-ide Actions run 41010257517, which prints `tests` 41 failed, 42 passed, 83 total; the causes: the header of `etc/validate-catala.mjs`, whose author is the same; "reproduced on macOS" is the original author's word).
> The refusals quoted in this spec (a module name that does not match its file name, a line that starts with `>`, a structure with no fields, a scope call outside a scope) give the same result on the release (the original author's check; no CI run exercises the refusals).
> The wording differs for the structure with no fields: the release's message has the form "The struct <name> does not have any fields; give it some for Catala to be able to accept it" (the original author's reproduction, with a struct of his own), where the quotation in §8.11 is the commit's.
> Catala 1.3.0 (released 2026-09-30) contains `fdf4ccd5`; `clerk test` passes all 83 tests on it, measured 2026-10-30 on the goldens as legalese/l4-ide#786 left them (Actions run 41034218632); its carry, legalese/l4-ide#918, merged on 2026-12-02, and on that day the CI job `catala-validate` passed all 15 goldens, 529 tests, on 1.3.0 (run 46857485172).
> The install route is in `doc/exports/catala.md`, "Which Catala to check it with".

---

## 0. Ruling status

| ruling | state        | detail                                                  |
| ------ | ------------ | ------------------------------------------------------- |
| R1     | **ANSWERED** | as proposed: scopes for `@export`, toplevels, §8.1      |
| R1.1   | **ANSWERED** | 2026-09-08: refuse a scope call from a toplevel, §8.1.1 |
| R1.2   | **ANSWERED** | 2026-09-21: the import closure is scanned, §8.1.2       |
| R1.3   | **ANSWERED** | 2026-09-21: directives are reachability roots, §8.1.3   |
| R2     | **ANSWERED** | as proposed: `decimal`; `money` never inferred, §8.2    |
| R3     | **ANSWERED** | as proposed: `YMD` native, `Date` emitted, §8.3         |
| R4     | **ANSWERED** | **REVERSED**: Mode B primary, hardened gate, §8.4       |
| R5     | **ANSWERED** | as proposed: combinator absorption only, §8.5           |
| R6     | **ANSWERED** | as proposed: reject recursion, no synthesis, §8.6       |
| R7     | **ANSWERED** | as proposed: L4 oracle, JSON expected blocks, §8.7      |
| R8     | **ANSWERED** | as proposed: literate envelope from inert style §8.8    |
| R9     | **ANSWERED** | as proposed: harness never a build dep, §8.9            |
| R9.1   | **ANSWERED** | 2026-09-08: `CATALA_CHECK_REQUIRED`, CI filter, §8.9    |
| R10    | **ANSWERED** | as proposed: `TYPICALLY` → `context`, §8.10             |
| R11    | **ANSWERED** | as proposed: opaque strings elided with warning §8.11   |
| R11.1  | **ANSWERED** | 2026-09-21: a wholly-elided structure is elided, §8.11  |

All eleven rulings were **ANSWERED by Meng on 2026-08-16**: R1–R3 and R5–R11 as proposed; R4
reversed — Mode B (exception-ladder emission) is the primary rendering, with the equivalence gate
hardened rather than the mode flagged off (§8.4 records the reversal and what it changes in §10's
sequencing). Each ruling retains its evidence, cost, and the case against in §8, per house style.

## 1. Purpose, direction, precedent

Direction for v1 is **L4 → Catala** only, the same direction as the OpenFisca bridge. The reverse
direction (Catala → L4) is analysed in §5.2 because the overlap is asymmetric in an instructive
way, but it is a non-goal (§9).

The OpenFisca precedent fixes the shape: `lowerModule :: Module Resolved -> Either [LowerError] …`
consuming the `@export`-annotated `DECIDE`/`MEANS` subset over a subject record, rejecting
everything else **with a named diagnostic** rather than silently narrowing
(`jl4-core/src/L4/OpenFisca/Lower.hs:1-9,61` **[E]**). Its documentation discipline also carries
over: golden tests prove regression-stability only; a "round-trip" is an execution of the emitted
artifact in the real target toolchain against values L4's own evaluator produced
(`jl4/examples/openfisca/L4-OPENFISCA.md` §6 **[E]**).

What Catala buys that OpenFisca did not:

1. **A semantics-first target.** Catala's kernel is a formalised default calculus
   (`doc/formalization/Catala.DefaultCalculus.fst` **[E]**) with exact-rational arithmetic —
   `decimal` is `Q.t`, `money` is integer cents (`runtimes/ocaml/catala_runtime.mli:25-31` **[E]**)
   — so the float32 divergence caveat that caps OpenFisca round-trip fidelity
   (`L4-OPENFISCA.md` §6 **[E]**) simply does not arise. Numeric round-trips can demand equality,
   not tolerance.
2. **Its toolchain runs on our output.** Emitted Catala is admitted to `catala html/latex`
   (literate weave), the `explain` plugin (formula-graph "why" output), `json_schema` (form
   generation), `api_web` (JS bindings), and the Z3 `proof` plugin
   (`compiler/plugins/`, `compiler/verification/conditions.mli` **[E]**) — five Catala-side
   analogues of L4's own weave, ladder, wizard, service, and `#CHECK` stories (§4.12).
3. **Ecosystem reach.** Catala compiles to OCaml, Python, C, and Java with maintained runtimes
   (`runtimes/` **[E]**); one L4 source reaches four more host languages through a
   peer-reviewed compiler rather than through our own emitters.

## 2. Catala's expressive domain, as verified

A capsule of what the transpiler is aiming at; every claim **[E]** at `d37aca74` unless marked.

- **Kernel.** One construct beyond simply-typed lambda calculus: the default term
  `⟨ exceptions | justification :- consequence ⟩`. Evaluation reduces all exceptions; zero
  survivors → test the justification (true → consequence, false → _empty_); one survivor → its
  value; two or more → **Conflict** error (`Catala.DefaultCalculus.fst:186-224`). Emptiness that
  reaches an output raises **NoValue** at runtime; conflict raises **Conflict**
  (`runtimes/ocaml/catala_runtime.mli:68-77`). Exceptions are evaluated eagerly, so a
  `DivisionByZero` in a _losing_ exception branch still traps
  (`compiler/shared_ast/interpreter.ml:977-999`).
- **Scopes.** A scope is a record-to-record function whose variables carry IO qualifiers:
  `input` (caller-supplied, not definable in-scope), `internal`, `output`, and `context`
  (**reentrant**: the scope defines it, the caller may override, and the caller's value takes
  priority as an exception over the scope's own rules —
  `compiler/dcalc/from_scopelang.ml:100-129`). Sibling `definition`s at one priority level are
  exceptions to _each other_ (simultaneous truth = Conflict); `label`/`exception` chains build an
  arbitrary-depth priority DAG (`compiler/scopelang/from_desugared.ml:360-488`).
  `condition`-typed variables carry an implicit `false` base case and so can never raise NoValue
  (`from_desugared.ml:521-527`). Variables may chain sequential `state`s. Scopes call subscopes
  (with per-argument exception trees) or are invoked in expressions:
  `output of S with { -- x: … }`.
- **Types.** `boolean`, `integer` (ℤ), `decimal` (exact ℚ), `money` (integer cents; ×/÷ round to
  the cent, half-away-from-zero — `catala_runtime.ml:1101-1125`), `date`, `duration`,
  `code_location`, structs, enums (with payloads), `list of`, `optional of` (`Present`/`Absent`),
  tuples, `anything of type t` prenex type variables, abstract `external` types. **There is no
  string base type** — `typ_lit = TUnit | TBool | TInt | TMoney | TRat | TDate | TDuration | TPos`
  (`compiler/shared_ast/definitions.ml:244`); text exists only via the
  `declaration type Text: external` escape hatch with hand-written per-target runtimes
  (`tests/modules/good/text.catala_en`).
- **Restrictions.** No recursion of any kind — self-referencing scope variables
  (`compiler/desugared/dependency.ml:200-206`), self-referencing toplevel definitions and
  self-calling scopes (`compiler/scopelang/dependency.ml:151-153,169-170`), and recursive _types_
  (`dependency.ml:300-301,322-323`) are all rejected (`tests/func/bad/recursive.catala_en`). No
  anonymous lambdas in the surface _syntax_ (a `Lambda` node exists in the surface AST,
  `ast.mli:187`, but only the parser's list-combinator desugarings construct it — there is no
  lambda token). Effectively first-order: declared function _arguments_ are
  data-only (`compiler/surface/ast.mli:59-62`), and dcalc invariants forbid functions returning
  functions and partial application (`compiler/dcalc/invariants.mli:30-41`). Function-typed struct
  fields and closures do exist. Iteration happens exclusively through built-in list combinators
  (`map each`, `list of … such that`, `exists`/`for all`, `combine all … initially`, `sort`,
  `content of … such that … is minimum`, `number of`, `Integer.sum`, …).
- **Dates.** `date ± duration` where the duration has month/year components is **ambiguous by
  default and fatal** (`AbortOnRound`, `compiler/shared_ast/operator.ml:429`): Jan 31 + 1 month
  aborts unless a `date round down` (clamp: Feb 28/29) or `date round up` (overflow to Mar 1)
  declaration is in force — and that declaration is a **scope-use item** (per `scope X:` block,
  `ast.mli:220-224`), never global. The rounding itself lives in the vendored
  `runtimes/ocaml/dates_calc/dates_calc.ml:137-143` (`prev_valid_date`/`next_valid_date`).
  Duration literal units are exactly year/month/day — no week or sub-day units (`ast.mli:138`).
- **Envelope.** Source is a Markdown-shaped literate file; law text is prose, code lives in
  ` ```catala ` fences, module interfaces in ` ```catala-metadata ` fences, recorded CLI tests in
  ` ```catala-test-cli ` fences (`compiler/surface/lexer.cppo.ml:902-983`). A module file must
  declare `> Module Foo` where `Foo` matches the capitalised file basename
  (`compiler/surface/parser_driver.ml:521-537`); dialect is fixed by extension (`.catala_en`).
  `#[test]`-attributed scopes are the runnable test population.
- **Verification.** The `proof` plugin generates exactly two verification-condition kinds per
  variable: **NoEmptyError** (some rule always applies) and **NoOverlappingExceptions** (at most
  one exception fires), discharging them with Z3; user `assertion`s are _hypotheses_, not goals
  (`compiler/verification/conditions.mli:23-29`; hypothesis role at
  `verification/solver.ml:34-38`). Invocation: `catala proof --plugin-dir=… \
--disable-counterexamples` (`tests-extra/proof/good/assert.catala_en:36-41`).

### 2.1 Stdlib, attributes, and toolchain facts (review round) — all **[E]**

Facts surfaced by the full-repo sweep that the first draft missed; each changes a design point.

- **The stdlib is implicitly imported into every module** (`parser_driver.ml:748-763`; disable
  with `--no-stdlib`): `Stdlib_en` re-exports `Date`, `Duration`, `MonthYear`, `Period`, `Money`,
  `Integer`, `Decimal`, `List` (`stdlib/stdlib_en.catala_en:23-30`). Consequences for us:
  `Decimal.sum` exists (`stdlib/decimal_en.catala_en:116`) and is what L4 `sum` lowers to under R2
  (the first draft said `Integer.sum`, which was wrong for decimal-typed lists); the surface
  `sum <type> of` form is **deprecated** (`ast.mli:118`) and must never be emitted;
  `List.nth_element` and friends return `optional of`, so L4 index access survives Maybe-shaped
  (`stdlib/list_en.catala_en:25`); `Date` carries `add_round_down/up`, `of_year_month_day`,
  `first/last_day_of_month/year`, a `Month` enum, and rounding-explicit age predicates
  (`is_old_enough_rounding_down` etc.) — prime targets for `daydate.l4` alignment (§4.6); and a
  whole `Period` interval-algebra module exists (`stdlib/period_en.catala_en` — `overlaps`,
  `covers`, `intersection`, `split_by_month/year`), relevant to any future period-typed mapping.
- **Attribute inventory** (`compiler/desugared/name_resolution.ml:155-318`): `#[test]`,
  `#[error.message = "s"]` (on `assertion`/`impossible` only), `#[doc = "s"]` (or `##` docstring
  lines), `#[description = "s"]` and `#[label = "s"]` (on any declaration — landed 2026-06-16),
  `#[debug.print]`, `#[json = "s"]` (external values), `#[implicit_position_argument]`; plugins
  may register more. `@desc`/`@ref` now have native landing spots (§4.9).
- **`impossible`** is a first-class fatal expression, legal as a match arm or whole body, with
  `#[error.message]` for the message (`tests/enum/good/impossible.catala_en:14-16`) — the natural
  target for L4 refusal values (R3).
- **Expression forms missed in the first draft**: `xor`; `but replace { -- f: v }` functional
  record update; 1-based tuple projection `t.2`; inline `assertion e in e'`; pattern _test_ with
  binding and guard (`x with pattern C content y and y >= 2`); `lst contains e`; `l1 ++ l2`;
  `maximum/minimum of l or if list empty then d`; zip-map `map each (x, y) among (l1, l2)`;
  multi-key `sort all x among l in increasing order of k1 and then k2`; typed operator suffixes
  (`+$`, `>=@`, …) on all arithmetic _and comparison_ operators.
- **Visibility is positional, not keyword**: declarations inside a ` ```catala-metadata ` fence
  are public, inside a ` ```catala ` fence private (`ast.mli:322-328`;
  `tests/modules/bad/mod_use.catala_en`). This is the mechanism behind R1's public/private split —
  exported scopes' declarations go in the metadata fence, helpers stay in code fences.
- **Modules**: `> Using Foo as F` with dotted access; `> Include: file.catala_en` textual
  inclusion (with `@ p.NN` page refs rendered by the LaTeX backend); emitted files may therefore
  import a shared helper module (R1's dedup question is _feasible_, still not decided). Module
  name matching is on a normalised `String.to_id`, not byte-exact (`string.ml:42`).
- **Numeric literal surface**: integers take **no** thousands separator (the cheat-sheet's
  `65,536` is wrong — `lexer.cppo.ml:820-823`); money literals max two fraction digits; date
  literals are `|YYYY-MM-DD|`; percent literals are decimals.
- **Test/CLI machinery**: `catala typecheck` exists; `test-scope` is not a catala verb — clerk
  rewrites it to `interpret --scope=…` (`clerk_runtest.ml:96-99`); `#[test]` scopes must have
  **no `input` variables** (`context` is fine — filled with ∅; `shared_ast/scope.ml:150-153`);
  `catala test-scope S --input '{"x": …}'` supplies inputs as JSON and `-F json` renders outputs
  as JSON (`tests/json/good/dates.catala_en:19`) — which dissolves R7's output-canonicalisation
  problem (§8.7); `--autotest` bakes interpreter results into compiled artifacts as assertions;
  `json-schema -s S` emits `[input schema, output schema]`. Working in a directory requires
  `clerk start` once (stages the stdlib into `_build/libcatala`); bare `catala` errors without it,
  and `clerk` shells out to `ocamlc`, so the opam switch must be on `PATH` (`opam exec --`).
- **Versioning near-misses, confirming §5.1**: an `[archive]` law-heading marker is lexed and then
  **never consumed** by any backend (`lexer_common.ml:34-43`; zero non-parser references), and
  `## Title | LEGIARTI…` heading IDs only emit Légifrance hyperlinks in the French HTML weave.
  Time-dependent law is hand-encoded as `input current_date` plus date-conditioned
  definitions/exceptions (`tests-extra/proof/good/assert.catala_en:5-22`).
- **Release policy** (`doc/RELEASE.md:11-15`): syntax break ⇒ major version bump, stdlib break ⇒
  minor — which tells R9 what a version pin protects against. In-repo tutorial/reference does not
  exist; the book lives at book.catala-lang.org.

## 3. L4's expressive domain, by layer

Keyword ground truth: `jl4-core/src/L4/Lexer.hs:244-330` **[E]**.

1. **Constitutive / decision layer.** `DECLARE` records and enums-with-payloads;
   `GIVEN`/`GIVETH`/`DECIDE`/`MEANS` functions (higher-order, polymorphic, recursive, mixfix
   names); `CONSIDER`/`WHEN` pattern matching with a landed exhaustiveness oracle; `BRANCH`
   first-match cascades; `IF`/`THEN`/`ELSE`; `WHERE` local helpers; `LIST`, `MAYBE`, `SET OF`
   (prelude); `UNLESS` — **pure sugar for `AND NOT`**, precedence 1
   (`jl4-core/src/L4/Parser.hs:1669-1683` **[E]**); `ASSUME` for uninterpreted inputs.
2. **Regulative layer.** `DEONTIC` contracts: `PARTY p MUST|MAY|SHANT action WITHIN d HENCE …
LEST …` (`Parser.hs:2374-2414` **[E]**), `FULFILLED`/`BREACH`, `RAND`/`ROR` parallel
   composition, `#TRACE` residuation against timestamped event streams.
3. **Temporal layer.** `EVAL … UNDER RULES EFFECTIVE AT <date>` and the four DATE-valued EVAL pins
   (`jl4-core/src/L4/TemporalContext.hs` **[E]**; commit `c57ca4df`-era work, Phase 1 merged).
4. **Effect / ledger layer.** `FETCH`/`POST`/`ENV`, `RECORD`/`COMMIT`/`ATTEST`/`RECALL`
   (`Parser.hs:2100-2238` **[E]**).
5. **Annotation layer.** `@export` (deployment surface), `@desc` (parameter/scale conventions the
   OpenFisca lowering keys on), `@ref`/`@ref-src`/`@ref-map` (provenance), `@nlg`, and
   `TYPICALLY` — reintroduced 2026 as **metadata-only** literal defaults, type-checked but not
   operational (`jl4-core/src/L4/TypeCheck.hs:1268-1306`, commit `27cd4770` **[E]**; the status
   header of `TYPICALLY-DEFAULTS-SPEC.md` predates this and is corrected in this branch).

The overlap with Catala is: **all of layer 1 minus strings, general recursion, and general
higher-order functions; layer 5 partially (and profitably); layers 2, 3, 4 not at all** (§5.1).

## 4. The overlap, construct by construct

Verdicts: **CLEAN** (structure-preserving), **RESTRICTED** (maps under a side condition),
**EMULATED** (maps through emitted helper code), **OUT** (rejected with a diagnostic).

| L4 construct                                              | Catala construct                                                                          | verdict    | ref   |
| --------------------------------------------------------- | ----------------------------------------------------------------------------------------- | ---------- | ----- |
| `DECLARE X HAS …` (record)                                | `declaration structure X: data …`                                                         | CLEAN      | §4.1  |
| `DECLARE X IS ONE OF …` (± payloads)                      | `declaration enumeration X: -- C content T`                                               | CLEAN      | §4.1  |
| `MAYBE` / `JUST v` / `NOTHING`                            | `optional of` / `Present content v` / `Absent`                                            | CLEAN      | §4.1  |
| `LIST OF T`, list literals                                | `list of T`, `[ a; b; c ]`                                                                | CLEAN      | §4.1  |
| `STRING` computation (12 string builtins)                 | — (no string base type)                                                                   | OUT        | §4.8  |
| `STRING` fields/params never inspected                    | dropped with a warning (R11)                                                              | RESTRICTED | §4.8  |
| `NUMBER`                                                  | `decimal` (default) / `integer` (forced contexts)                                         | RESTRICTED | §4.5  |
| `BOOLEAN`, `DATE`                                         | `boolean`, `date`                                                                         | CLEAN      | §4.6  |
| record construction `WITH` / access `'s`                  | `X { -- f: v }` / `x.f`                                                                   | CLEAN      | §4.1  |
| `GIVEN…GIVETH…MEANS` (first-order, total)                 | `declaration f content T depends on … equals e`                                           | CLEAN      | §4.2  |
| `@export` decision over a subject record                  | `declaration scope` (inputs = params, one `output`)                                       | CLEAN      | §4.2  |
| `WHERE` helpers                                           | `let … in` / private toplevel declarations                                                | CLEAN      | §4.2  |
| `ASSUME`d inputs                                          | scope `input` variables                                                                   | CLEAN      | §4.2  |
| higher-order arguments (beyond combinators)               | — (data-only function arguments)                                                          | OUT        | §4.2  |
| recursion (incl. `FOLLOWED BY` structural)                | — (all recursion rejected)                                                                | OUT        | §4.2  |
| polymorphic helpers                                       | `anything of type t` toplevels; else monomorphise                                         | RESTRICTED | §4.2  |
| `IF`/`THEN`/`ELSE`, `AND`/`OR`/`NOT`                      | `if…then…else`, `and`/`or`/`not`                                                          | CLEAN      | §4.3  |
| `IMPLIES`                                                 | `(not a) or b` (no native implies)                                                        | EMULATED   | §4.3  |
| `UNLESS`                                                  | `and not …` (Mode A) or `exception` (Mode B)                                              | CLEAN      | §4.4  |
| `CONSIDER`/`WHEN` on enums (+ `OTHERWISE`)                | `match … with pattern -- C content x : …` (+ `anything`)                                  | CLEAN      | §4.3  |
| `CONSIDER` on literals (`WHEN 0 THEN …`)                  | `if`/`else` chain (constructor-only patterns)                                             | EMULATED   | §4.3  |
| `BRANCH` first-match cascade                              | `if`/`else` chain (Mode A) or exception ladder (Mode B)                                   | EMULATED   | §4.4  |
| `map`/`filter`/`fold`/`any`/`all`/`sum`/`length`          | `map each`/`list of…such that`/`combine all`/`exists`/`for all`/`Decimal.sum`/`number of` | CLEAN      | §4.7  |
| `SET OF` + `UNION`/`INTERSECT`/`` `LESS` ``               | sorted-dedup `list of` + emitted helper functions                                         | EMULATED   | §4.7  |
| `#EVAL` / `#ASSERT`                                       | `#[test]` scope + ` ```catala-test-cli ` expected block                                   | CLEAN      | §4.10 |
| `TYPICALLY` metadata on a decision's `GIVEN`              | `context` variable (caller-overridable default)                                           | CLEAN      | §4.4  |
| `@desc` on an exported decision                           | `#[description = "…"]` on the scope declaration                                           | CLEAN      | §4.9  |
| inert-style scaffolding, `§` headers, `@ref`              | literate law text + Markdown headings                                                     | CLEAN      | §4.9  |
| `PARTY MUST`/`HENCE`/`LEST`, `RAND`/`ROR`, `#TRACE`       | —                                                                                         | OUT        | §5.1  |
| `RECORD`/`COMMIT`/`ATTEST`/`RECALL`, `FETCH`/`POST`/`ENV` | —                                                                                         | OUT        | §5.1  |
| `EVAL … UNDER RULES EFFECTIVE AT`                         | — (per-version emission workaround only)                                                  | OUT        | §5.1  |

### 4.1 Types

Records, enums with payloads, `MAYBE`, and lists are isomorphic — Catala's `optional of` with
`Present`/`Absent` landed 2025-07 (`00c4daa5`, #839) and matches `MAYBE`
constructor-for-constructor. L4 names are
mangled to Catala's lexical classes (lowercase snake_case idents; capitalised struct/enum/scope
names; the module name must equal the capitalised emitted-file basename,
`parser_driver.ml:521-537` **[E]**), folding Unicode per the precedent of DMN ruling R3.

### 4.2 Functions, scopes, application

The load-bearing discovery of this study: **Catala's toplevel `declaration … depends on … equals`
fragment is a plain, default-free, total functional language** (**[E]**, re-verified in the
review round with a sharper citation: `process_topdef`, `compiler/desugared/from_surface.ml:
1760-1804`, builds toplevel bodies with plain `translate_expr` — and `from_surface.ml` contains
zero occurrences of `EDefault`/`edefault`, so _no_ surface expression form produces a default
term; every `EDefault` originates in `scopelang/from_desugared.ml`'s rule-tree pass, which runs
only on scope definitions). L4's
constitutive decision functions do not need to touch Catala's default machinery at all. The
emission split (R1): every `@export` decision becomes a _scope_ — because scopes are what Catala's
tooling (interpreter `-s`, `json_schema`, `api_web`, `explain`, proof VCs) operates on — and every
non-exported helper becomes a toplevel declaration, called with `f of a, b`.

Side conditions: arguments must be data (no function-typed parameters — reject, R5); no recursion
(reject, R6); polymorphic helpers survive as `anything of type t` toplevels when first-order,
otherwise are monomorphised per instantiation. `ASSUME`d module-level inputs — the "ASSUME-shaped"
style the DMN exporter already consumes — map directly onto scope `input` variables, which is a
cleaner landing than DMN's, since Catala scopes natively separate input/internal/output.

### 4.3 Branching and pattern matching

`CONSIDER` over enum constructors maps to `match … with pattern` one-for-one, including payload
binders (`-- Case1 content x :`) and `OTHERWISE` → `anything`. Both languages statically detect
non-exhaustiveness, at different severities: L4's oracle **warns** (`PatternMatchesMissing`,
`TypeCheck.hs:1934` at `8af7d332` via `git show`, not a working tree — landed on `unstable` via
PR #182; a fall-through raises `NonExhaustivePatterns` at runtime,
`EvaluateLazy/Exceptions.hs:45`), while Catala **errors**
(`compiler/dcalc/from_scopelang.ml:222-236` **[E]** — "The constructor %a of enum %a is missing
from this pattern matching"). L4 authors may mark deliberate partiality with `@nonexhaustive`
(`Lexer.hs:83,444`, `withNonexhaustiveFlag` `TypeCheck.hs:690-691` at `8af7d332` — present on
`unstable` since the #256 main-merge; absent from checkouts one merge behind, which briefly
misled this spec's session). The transfer therefore has a direction: a warned-but-tolerated
partial `CONSIDER` in L4 becomes a hard typecheck failure in the emitted module, so the lowering
treats the warning as an error for the export fragment, except that an `@nonexhaustive`-marked
`CONSIDER` lowers its missing arms to explicit `impossible` — the honest rendering of "the L4
author asserts these cases cannot arise", now backed by the author's own annotation. Catala's `-- anything :` wildcard arm
receives `OTHERWISE`, and `impossible` (optionally `#[error.message = "…"]`-annotated) is the arm
for cases L4 proves unreachable. Catala patterns are constructor-only:
`CONSIDER` over numeric or string literals and `BRANCH` cascades become `if`/`else` chains
(Mode A) — semantically exact, since both are first-match — or exception ladders (Mode B, R4).
Catala has no list patterns; `WHEN EMPTY / WHEN x FOLLOWED BY xs` is subsumed by the recursion
rejection (R6) except where it is a disguised combinator (§4.7).

### 4.4 Defeasibility: the asymmetric hole, and two profitable mappings

The headline asymmetry: **Catala's signature feature has no landed L4 counterpart.** L4's
`TYPICALLY` is metadata-only (`TypeCheck.hs:1268` **[E]**), `SUBJECT TO`/`NOTWITHSTANDING` is an
analysis-only spec, and `UNLESS` is monotone sugar (`Parser.hs:1669` **[E]**). Landed L4 is a
_total_ language: every exception is already compiled into explicit Boolean structure by the human
author. Consequently the forward transpiler never _needs_ default terms — a degenerate
unconditional `definition` collapses to a plain expression (`from_desugared` emits
`⟨⟨|true :- e⟩ | false :- ∅⟩` which the optimiser folds **[E]**).

But two L4 features map _onto_ the default machinery profitably:

1. **`TYPICALLY` → `context`** (R10). A `TYPICALLY`-annotated parameter of an exported decision
   becomes a `context` variable: the scope defines the default, the caller may override, and
   Catala's `merge_defaults` gives the caller's value exception-priority
   (`dcalc/from_scopelang.ml:72-129` **[E]** — `Expr.edefault ~excepts:[caller] … ~cons:callee`). This _operationalises_ in Catala what is only
   metadata in L4 — the strongest single argument that the two languages' domains overlap
   mid-feature rather than merely at the STLC core.
2. **`UNLESS` → `exception`** (R4, Mode B). `DECIDE p IF c UNLESS d` denotes `c AND NOT d`. The
   Mode B emission — `label base rule p under condition c consequence fulfilled` plus
   `exception base rule p under condition d consequence not fulfilled` — has the same truth table
   (d → false; else c → true; else the `condition` implicit-false base), reads like the statute's
   proviso in the weave, and gives the Z3 proof plugin something real to verify
   (NoOverlappingExceptions/NoEmptyError, §4.11). Truth-table equivalence must be machine-checked
   per construct before Mode B ships. A first executed instance of that check exists **[E]**: an
   emitted module carrying the Appendix A rule in both renderings plus an `AgreeAt` comparison
   scope typechecks, and a 7-point boundary grid (both sides of the age-65, income-100000, and
   veteran thresholds) reports `all_agree = true` under `clerk test`. The production gate is the
   same harness generalised: enumeration for boolean domains, Z3 elsewhere.

### 4.5 Numbers and money

L4 `NUMBER` is one exact-rational type; Catala splits `integer`/`decimal`/`money` and rejects
cross-type arithmetic without explicit conversion. Policy (R2): lower `NUMBER` to `decimal`
uniformly — Catala `decimal` is exact `Q.t` **[E]**, so unlike the OpenFisca float32 story there
is no precision cliff — inserting `integer of`/`decimal of` coercions at the finitely many
structurally-integer positions (list indices, `number of` counts). Never infer `money` in v1:
Catala money multiplication rounds to the cent half-away-from-zero (`catala_runtime.ml:1101-1125`
**[E]**), which silently changes results relative to L4's exact arithmetic; money is opt-in via a
future annotation, alongside any alignment with `jl4-core/libraries/currency.l4`.

### 4.6 Dates and durations

L4 `DATE` ↔ Catala `date` cleanly. But month/year arithmetic diverges three ways and no global
setting reconciles it (R3):

- L4 `YMD` **refuses** a date that does not exist, with a reason that says whether the month, the
  year or the day is wrong (`daydate.l4`). The exporter keeps those reasons: a `YMD` of literals is
  a date literal (or, for a year outside 0000 to 9999, a standard-library call) or an `impossible`
  carrying the reason, and any other `YMD` calls an emitted helper,
  `l4_ymd`, that checks the same things in the same order. Catala's own `Date.of_year_month_day` is
  not used for it, because `integer of` would round a fractional part into a different date.
- L4's lenient `Date day month year` is serial arithmetic that **rolls overflow forward**
  (`daydate.l4:71-80` **[E]**: Feb 31 → Mar 3) — this equals _neither_ Catala `date round down`
  (Feb 28) _nor_ `date round up` (Mar 1) **[E]** (`dates_calc.ml:145-158`). It is nonetheless
  _expressible_: day-granular arithmetic (`date + n day`) is never ambiguous, so the transpiler
  emits a `daydate`-equivalent helper computing month offsets in days, exactly as `daydate.l4`
  itself does.
- L4 has no duration type (daydate uses `NUMBER`s of days); Catala durations are first-class.
  Emitted arithmetic uses literal `n day` durations, sidestepping the ambiguous month/year forms
  entirely, so emitted scopes need no `date round` declaration. (As designed. As built, `signed PLUS 30` is written `signed + 30.0`, and `paid MINUS signed` as a number, and Catala refuses both.)

The review round found the stdlib already carries most of what the R3 helper would hand-write
**[E]**: `Date.of_year_month_day` / `to_year_month_day` / `get_year|month|day`,
`add_round_down`/`add_round_up` (functional equivalents of the scope-level `date round`
declarations), `first/last_day_of_month|year`, a `Month` enum, and rounding-explicit age
predicates (`Date.is_old_enough_rounding_down` — `stdlib/date_en.catala_en`). The emitted
daydate-equivalent helper should be written _against_ these rather than from scratch; only the
roll-forward overflow rule (Feb 31 → Mar 3) remains genuinely ours to emit. `YMD` refusal values
land on `#[error.message = "…"] impossible` (§2.1), which resolves R3's previously-undecided
sub-question — proposed answer recorded there.

### 4.7 Lists, sets, quantifiers

The combinator inventories align almost name-for-name: `map`/`filter`/`fold`/`any`/`all`/`sum`/
`length` map to `map each`/`list of … such that`/`combine all … in acc initially …`/`exists …
such that`/`for all … we have`/`Decimal.sum of`/`number of` **[E]** (syntax file lines 215-273;
the sum is the stdlib fold matching R2's `decimal` lowering — the first draft said `Integer.sum`,
and the surface `sum <type> of` form is deprecated and must not be emitted, `ast.mli:118`).
Beyond the draft's list, Catala also has `contains`, `++`, `maximum`/`minimum … or if list empty
then d`, zip-map over paired lists, multi-key `sort`, and `optional`-returning index access
(`List.nth_element`) — so L4's `elem`, append, bounded max/min, zips, and safe indexing survive
too (§2.1).
The lambda that L4 passes to a combinator is absorbed into Catala's binder syntax — this is the
only place lambdas survive (R5). L4's argmin/argmax-style patterns even have direct forms
(`content of x among l such that e is minimum or if list empty then d`). `SET OF` has no Catala
counterpart; v1 emulates sets as canonically-sorted deduplicated lists with emitted
`union`/`intersect`/`difference` helpers, accepting the same one-level-quotient caveat the L4
prelude already documents.

### 4.8 Strings

`STRING` _computation_ — any of the twelve string builtins — is **OUT**, rejected with a
diagnostic naming the offending expression, per the OpenFisca `LowerError` discipline. The only
Catala escape hatch is an `external` Text module requiring hand-written runtime code per target
(§2), which would violate the self-contained-output principle; revisit only if a concrete corpus
demands it. But measurement (§10.1) shows the corpora's strings are almost never computation:
they are opaque identity fields (`name IS A STRING` — BNA, roles.l4) and the OpenFisca `period IS
A STRING` plumbing convention. R11 therefore tolerates **uninspected** strings — dropped from the
emitted artifact with a per-site warning — instead of rejecting whole modules for them. Corpus
note: inert-style _scaffolding_ strings are not `STRING`-typed computation and are unaffected
(§4.9); wizard label strings (54 in `regcf-wizard.l4`) are UI content whose Catala counterpart is
the `json_schema`/`#[description]` path, not string values.

### 4.9 The literate envelope: L4's isomorphism becomes Catala's weave

Both languages stake their identity on isomorphism with the legal source. L4 carries verbatim
statute text inline as inert scaffolding and `§` section headers; Catala carries it as Markdown
prose around code fences, and its `html`/`latex` backends weave the two. The mapping (R8): `§`
headers → Markdown headings; inert scaffolding and `@ref` citations → law text preceding the
scope/definition they annotate. The emitted file is then a _legible literate document_, and
`catala latex --wrap` renders L4-authored law side-by-side with its formalisation for free —
a rendering path L4 does not currently own.

The review round adds _structured_ landing spots beyond prose **[E]** (§2.1): `@desc` →
`#[description = "…"]` on the declaration (2026-06-16 feature, consumed by `json_schema`-style
tooling); short doc comments → `##` docstring lines (sugar for `#[doc]`); `@ref-src` with a page
reference → the `> Include: file.pdf @ p.NN` form the LaTeX weave renders — which answers R8's
previously-undecided `@ref-src` sub-question in the affirmative.

### 4.10 Tests

Every `#EVAL`/`#ASSERT` in the source module becomes a `#[test]` scope whose inputs are the
literal arguments and whose expected output is recorded in a ` ```catala-test-cli ` block (R7).
The oracle is L4's own evaluator, exactly as `roundtrip_check.py` does for OpenFisca: `clerk test`
passing proves L4↔Catala agreement on those points — not law-conformance, and the spec keeps the
OpenFisca doc's three-tier honesty (golden / executed round-trip / law-validated).

Two operational facts from the review round shape the emission **[E]**: a `#[test]` scope may
have no `input` variables (`shared_ast/scope.ml:150-153`), so the test scope always _wraps_ the
scope under test with literal arguments (as Appendix A does); and the expected block should use
the JSON forms — `$ catala test-scope T -F json`, optionally `--input '{…}'` — because Catala's
human rendering writes `1,000.0` where L4 writes `1000`, and JSON output
(`{"result":"1000"}`-style exact rationals) removes that canonicalisation problem instead of
solving it (amends R7, §8.7). The first executed round-trip exists: Appendix A's `#EVAL` yields
`1000` in L4 and its emitted `#[test]` scope yields `1,000.0`/`clerk test` green in Catala.

### 4.11 Verification

Catala's proof plugin checks only NoEmptyError and NoOverlappingExceptions **[E]**
(`conditions.mli`), which are trivially satisfied by Mode A output (no defaults, `condition`
implicit-false). This is an argument _for_ Mode B (R4): exception-ladder emission gives the VCs
content, and a Z3-discharged "no two provisos overlap" is a new verification product for L4
corpora. The pipeline is executed **[E]**: `catala-proof` installs from the same opam pin (z3
via opam), and `catala proof` over the Mode B module reports "No errors found during the proof
mode run" — with the honesty note that on the seed example both VCs are near-trivial (single
exception; `condition` base), so this validates the toolchain path, not yet an interesting
proposition. P4's exit remains a corpus with genuinely overlapping-looking provisos.

Route disclosure (portfolio seam S3, draft PR #262): everything in this section is the
**emitted-artifact route** — Z3 via the Catala proof plugin over our emitted code, proving
properties _of the emitted module_ (its exception ladders don't overlap, its defaults are
non-empty). It is distinct from the direct SMT lowering route
(`VERIFICATION-BACKEND-LOWERING-SPEC` Phase 1), which proves properties of the L4 source
itself. Both routes stand; any proof claim made from this spec's pipeline names this route. Conversely L4-side verification (exhaustiveness oracle, `#CHECK`, ROBDD tooling) runs
_before_ emission and transfers its guarantees into the total fragment.

### 4.12 Tooling mirrors

Independently evolved, near-isomorphic pairs — evidence that the two projects occupy the same
niche: Catala `explain` ↔ L4 ladder/`#EVALTRACE`; `json_schema` ↔ jl4-service schema export;
`api_web` ↔ L4 web-app generation; `clerk` inline expected-output tests ↔ L4 golden files;
`#[test]` scopes ↔ `#EVAL` directives; literate weave ↔ inert style. The transpiler makes each
Catala tool a consumer of L4 sources.

## 5. What does not map

### 5.1 Forward losses (L4 → Catala): the layer boundary

Layers 2-4 are rejected with diagnostics, not silently dropped:

- **Regulative.** Catala has no deontic, event, party, or trace notion; nothing in
  `surface/ast.mli` **[E]** models obligation or time-bounded action. A `DEONTIC`-typed
  declaration or `PARTY` block is OUT. (Encoding an LTS as scope-per-step data would be a
  simulation, not a mapping; explicitly out of scope.)
- **Temporal.** No rule-version axis exists in Catala; applicability-over-time is encoded manually
  as `date` conditions (canonical pattern: `input current_date` + date-guarded definitions,
  `tests-extra/proof/good/assert.catala_en:5-22` **[E]**). The sweep confirmed the absence is
  real, not an oversight: an `[archive]` law-heading marker is lexed and never consumed by any
  backend (§2.1). Workaround, not v1: emit one module per version snapshot, pinning
  `EVAL … UNDER RULES EFFECTIVE AT d` at emission time. A richer future mapping — L4 rule
  versions → date-guarded exception ladders on Catala's own idiom — would be a Mode B extension
  and inherits Mode B's machine-checked-equivalence gate.
- **Effects/ledger.** `FETCH`/`POST`/`ENV`/`RECORD`/`COMMIT`/`ATTEST`/`RECALL` — Catala is pure;
  OUT.
- **Strings** (§4.8), **general recursion** (R6), **general higher-order code** (R5), and
  `@nlg`/`@ref-map` annotation semantics beyond prose emission (§4.9).

### 5.2 Reverse losses (Catala → L4), recorded for the future

The mirror-image hole: Catala **exception trees, `context` reentrancy, variable `state` chains,
`scope … under condition`, and `date round` policies** have no landed L4 counterparts. A reverse
transpiler need not wait for L4 defeasibility, though: Catala's own compiler flattens all default
terms into option-typed total code at lcalc (`handle_exceptions`,
`runtimes/ocaml/catala_runtime.mli` **[E]**), so Catala→L4 can piggyback that pass and emit total
L4 — at the cost of the priority _structure_, which is precisely what
`SUBJECT-TO-NOTWITHSTANDING-SPEC.md` would need to receive it. That spec's §6 acquires a concrete
foreign customer here: Catala's `label`/`exception` DAG is an existence proof of the semantics L4
would adopt, formalised and battle-tested.

## 6. The v1 source fragment, precisely

`l4 catala` accepts a type-checked module **and its import closure** (§8.1.2, 2026-09-21: an
imported `DECLARE` is resolved and re-declared in the single emitted module when the emitted code
reaches it, and an imported non-exported helper is lowered to a toplevel like a local one; the
stdlib contributes declarations only, its functions being absorbed by R5 and R3) containing:
`DECLARE` records/enums; first-order,
non-recursive, monomorphic-or-prenex `GIVEN`/`GIVETH`/`MEANS`/`DECIDE` functions over
`BOOLEAN`/`NUMBER`/`DATE`/records/enums/`MAYBE`/lists; `CONSIDER`/`BRANCH`/`IF`/`WHERE`;
prelude list combinators with literal lambda arguments; uninspected `STRING` fields/params under
R11's elision; `ASSUME`d inputs; `@export`/`@desc`/`@ref`/`TYPICALLY` annotations;
`#EVAL`/`#ASSERT`. Dates are the whole of R3: `YMD` maps to native construction, and the lenient
`Date day month year` maps to the emitted day-granular helper (§8.3 addendum).
(For a month below 1 the helper goes back into the year before, `Date 10 0 2026` being 10 December 2025, where L4 itself says January: a fault of L4, legalese/l4-ide#1625.
As built, Catala refuses some of what is written, and the exit status is 0: days added to a date, or one date taken from another; a computed field of a record; a `Date` in an `#EVAL` of a file whose rules have none, because the helper is then left out; two rules of one name in two sections; a type with only a name; an operator that the file defines for itself; a value called `Present` or `Absent`; and a record called `Date`, `Number` or `Boolean`.)

`SET OF` is **not** in the accepted fragment. §4.7's emulation is designed and not built — there is
no set case in `lowerType`, so a `SET OF` type reaches the "outside the v1 Catala fragment"
rejection like any other. (An earlier draft of this section listed it as accepted, which described
a plan in the present tense; the status header said the opposite, and §6 is the section a reader
consults for this question.)

Everything else — `STRING` computation, recursion, function-typed parameters, `DEONTIC`/`PARTY`,
`#TRACE`, ledger/effect keywords, temporal pins — is rejected with a `LowerError` naming the
construct and its source range, in one batch (all errors reported, not first-error-wins),
following `OpenFisca.hs`'s "cannot compile these decisions" presentation **[E]**.

### 6.1 Operator strictness: L4 short-circuits, Catala's `and`/`or` do not

Measured, both directions, against L4's evaluator and catala 1.2.1:

| expression                                              | L4      | Catala as `and`/`or`               |
| ------------------------------------------------------- | ------- | ---------------------------------- |
| `FALSE AND (5 / 0 GREATER THAN 1)`                      | `FALSE` | aborts: division by zero           |
| `g's n EQUALS 0 OR 100 / g's n GREATER THAN 5`, n=0     | `TRUE`  | aborts: division by zero           |
| `(if (0.0 = 0.0) then true else ((100.0 / 0.0) > 5.0))` | —       | `true` — Catala's `if` **is** lazy |

(As built, two more things are worked out in Catala before they are needed, and not in L4: a `WHERE`, which is written as a `let`, and an input of a call. So `IF d EQUALS 0 THEN 0 ELSE q WHERE q MEANS n DIVIDED BY d` stops in Catala when `d` is 0: legalese/l4-ide#1623.)

So the emitter never writes Catala's `and`/`or` for an L4 connective. `a AND b` is
`if a then b else false`, `a OR b` is `if a then true else b`, and `a IMPLIES b` is
`if a then b else true` (a literal left operand folds away, so inert scaffolding does not wrap
every rule it annotates in `if true then …`). This is not a stylistic choice: the guard-then-use
idiom — `x IS 0 OR total / x > k`, `x IS NOT 0 AND total / x > k` — is ordinary in rules-as-code,
and under strict `or` it compiles to a module that raises where the source returns a value. Nothing
warned: `catala typecheck` was green and only an `#EVAL` that happened to exercise the guarded
value failed.

The same divergence reaches Mode B by a different route. Catala's default calculus evaluates
**every** rung's condition to decide which apply, while L4's cascade stops at the first guard that
holds. The lowering therefore declines to ship a ladder when any condition **after the first** can
raise — a division, a modulo, or a bounds-checked date — and records the reason in the artifact as
a Mode A fallback. The first condition is exempt (both readings evaluate it) and so are the
consequences (neither reading evaluates an arm it did not select).

Measured 2026-11-25 with catala 1.2.1 (§8.4, "Refined for a raise behind an earlier arm"): for the ladder of a cascade, Catala reaches a later rung's condition only where no earlier arm applies, but for an `UNLESS` ladder it evaluates a proviso's condition where the base does not hold, so the premise above holds for provisos and not for cascades.

## 7. Architecture

Mirror the OpenFisca triple under `jl4-core/src/L4/Catala/`:

- **`IR.hs`** — a Catala _surface_ IR: module, struct/enum decls, scope decls (name, inputs,
  outputs, context vars), toplevel declarations, expressions, `#[test]` scopes, literate segments
  (law-text blocks interleaved with fenced code). The IR models the concrete `.catala_en` file,
  not dcalc — we emit source, and `catala typecheck` is the downstream gate.
- **`Lower.hs`** — `lowerModule :: Module Resolved -> Either [LowerError] CatalaModule`, keyed on
  `@export` via `L4.Export.getExportedFunctions` like OpenFisca.
- **`Emit.hs`** — renders one literate `.catala_en` whose basename matches the emitted
  `> Module` name; ` ```catala-metadata ` fence for declarations, ` ```catala ` fences for scope
  bodies, law text from §4.9, ` ```catala-test-cli ` stubs for R7.
- **CLI** — `l4 catala FILE [-o FILE]` in `jl4/app/L4/Cli/Catala.hs`, registered beside
  `openfisca` in `jl4/app/Main.hs`.

Validation (R9): an `etc/validate-catala.mjs`-style harness that runs `catala typecheck` and
`clerk test` on emitted files **when a catala binary is present, skipping silently otherwise** —
the same never-a-build-dependency posture `etc/validate-dmn.mjs` takes toward dmnmd, which is a
standing repo rule. Operational facts the harness must honour **[E]**: the working directory
needs a one-time `clerk start` (stages the stdlib into `_build/libcatala`; bare `catala` errors
without it); `clerk` shells out to `ocamlc`, so invoke via `opam exec --switch=catala --` or with
the switch's bin on `PATH`; and expected-output comparison should use the `-F json` form (§4.10).

## 8. Open rulings

Each follows house template: evidence → proposal → cost → the case against → what it does not
decide.

### 8.1 R1 — unit of emission: scopes for `@export`, toplevels for helpers

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** Catala tooling (interpret `-s`, `json_schema`, `api_web`, `explain`, proof) is
scope-keyed **[E]** (§2); toplevel declarations are default-free plain functions **[E]** (§4.2).
**Proposal.** One scope per `@export` decision (inputs = subject-record fields flattened one
level, or the record itself as a single `input` — sub-ruling below), one `output`; every
non-exported reachable helper becomes a private toplevel declaration; unreachable code is not
emitted. Sub-ruling R1a: pass the subject record _whole_ as one `input` variable (no flattening),
because L4 house style already threads one record (`l4-house-style-given-records`), and Catala
struct inputs are first-class. **Cost.** Scope-call expressions at every inter-decision reference
(`(output of S with {…}).v`) are noisier than function calls. **Against.** Emitting _everything_
as toplevels would be simpler and more uniform; but it would make the output invisible to every
scope-keyed Catala tool, forfeiting §1's reason-2. **Not decided.** Whether helpers shared across
emitted modules deduplicate into a common emitted module.

#### 8.1.1 R1's composition condition is checked — ANSWERED 2026-09-08, built (smucclaw#958)

R1's split has a consequence its 2026-08-16 statement did not draw out, and which the implementation
did not enforce for three weeks: **Catala allows `output of S with { … }` only inside a scope body.**
So the scope/toplevel split is not free — an `@export`ed callee may be called from another
`@export`ed decision, and from an R7 `#[test]` scope, but **not** from a non-exported helper, because
that helper is a toplevel. The emitted file is not valid Catala.

Measured on `unstable` at `6e9b57bb` (an exported `the base`, a plain `the middle` calling it, an
exported `the top` calling that):

```
$ l4 catala chain.l4 > Chain.catala_en          # exit 0, nothing on stderr
$ clerk start                                   # catala needs a project root
$ catala typecheck Chain.catala_en              # exit 123
┌─[ERROR]─
│  Scope calls are not allowed outside of a scope.
├─➤ Chain.catala_en:21.11-47:
│ 21 │   equals ((output of TheBase with { -- n: n }).the_base + 1.0)
```

(The `clerk start` line is not decoration: a bare `catala typecheck` in a fresh directory fails
with "The standard library module Stdlib_en could not be found", which reads like a broken install
and is not. The witness now ships as `jl4/examples/catala/not-ok/export-chain-broken.l4`, so this
is re-runnable rather than a reconstruction.)

**Ruling.** Refuse at the call site. `l4 catala` exits 1 naming the callee, the caller and the
remedy (mark the caller `@export` too — the condition is all-or-nothing along the chain — or inline
it). Refusal, not a warning: the alternative is a file that every downstream Catala tool rejects,
and §6's standing position is that the fragment boundary is a diagnostic, not a silent narrowing.

**Two emission sites.** `scopeCall` (the direct call) and `fnRef1` (a combinator's function
argument, which R5 absorbs into `map each … among …`). The second had no context check at all, and
is pinned separately — see `jl4/examples/catala/not-ok/export-chain-{broken,combinator}.l4`.

**The flag is `cxInScope`, not `cxAssumeOK`, and the distinction is load-bearing.** An R7 `#[test]`
scope is a Catala scope, so it may call one — that is the whole of R7 — but it declares no `input`s,
so it may not read an `ASSUME`. Those are two questions and the emitter now asks them separately:

| body                    | `cxInScope` | `cxAssumeOK` | may call a scope                         | may read an `ASSUME` |
| ----------------------- | ----------- | ------------ | ---------------------------------------- | -------------------- |
| `@export` decision (R1) | yes         | yes          | yes                                      | yes                  |
| `#[test]` scope (R7)    | yes         | no           | yes, unless the callee reads an `ASSUME` | no                   |
| private toplevel (R1)   | no          | no           | no                                       | no                   |

The qualifier on the middle row is not pedantry: `scopeCall`'s _second_ guard still applies there,
because a test scope has no `input`s to forward a callee's `ASSUME`s from. The committed golden
records exactly that case (`expected/export-chain.catala_en`, notes block: "directive 2 did not
become a Catala `#[test]` scope"), so a table saying an unqualified "yes" would contradict an
artifact in the same commit. See "Not decided" below.

Keying the new refusal on `cxAssumeOK` would have refused every test scope the emitter produces.

**What review changed.** The split also repaired both `ASSUME` refusals, which ended "not from a
toplevel helper" even when the caller was a test scope. That wrong wording had reached a committed
golden.

**Coverage this created.** Before it, **no** `.l4` under `jl4/examples/catala/` contained an
`ASSUME` or a section `GIVEN` — enumerated, not sampled — so `collectAssumes`, `assumeClosure` and
the `ssAssumes` threading shipped untested by anything in the tree. `jl4/examples/catala/export-chain.l4`
now pins the positive case (the `@export`-everything hatch, with the binder threaded transitively
through a rung that never names it), and the R9 harness validates it with the real toolchain rather
than merely goldening it.

**Not decided.** R7 cannot test a binder-carrying scope: a `#[test]` scope has no inputs, so a
`#EVAL` of any rule reading a module-level binder is skipped with a note. `export-chain.l4` carries
one such directive deliberately, so the note sits in a golden. Whether R7 should grow a way to
supply those inputs is a separate question this ruling does not answer.

#### 8.1.2 R1 applies across the import closure — ANSWERED 2026-09-21

R1 says "every non-exported reachable helper becomes a private toplevel declaration". It did not say
_reachable in which module_, and the implementation answered "this one": every collector scanned the
single `Module Resolved` it was handed, so a `DECLARE` or a `DECIDE` in an imported file was
invisible to the lowering although the typechecker had resolved the name against it perfectly well.

The symptom named the wrong thing. `l4 check` succeeded and `l4 catala` exited 1 with

```
in `f`: type `R` is outside the v1 Catala fragment (§6)
```

for an `R` declared in the file next door — a message about the language's limits, for a defect in
the scan, and one an author could not act on.

**Ruling, three parts.**

1. **Declarations are read from the whole import closure.** The CLI flattens `tc.dependencies` and
   hands it over; `lowerModuleWith` takes it as an argument, and `[]` reproduces the old behaviour
   for any caller that has no closure to give.
2. **An imported helper is lowered exactly as a local one is** — a private toplevel in the emitted
   module. Refusing it and telling the author to inline it was the alternative and is declined: a
   helper is a helper wherever it was written, and the refusal would have made "one module owns the
   nouns, every other module imports them" — the house style this corpus is written in — unusable
   against this backend.
3. **The stdlib is a library, not code.** The prelude's and `daydate`'s _declarations_ are read
   along with everyone else's; their _functions_ are not, because R5's combinator recogniser and
   R3's date recogniser already absorb them into Catala's own list and date forms. Collecting them
   as helpers would take precedence over both (`lowerApp` consults the helper table before the
   recognisers), pull every prelude function an exported decision touches into the reachable set,
   and then refuse the module under R6 — `map` and `foldl` are recursive.

**Everything still lands in one emitted `.catala_en`.** Catala has modules of its own and an L4
`IMPORT` could in principle become a `> Using`; that is out of scope for v1. An imported `DECLARE`
the emitted code reaches is re-declared in the output module.

**What "reaches" means, because the closure is large.** An imported declaration is emitted only when
the emitted code reaches it, transitively through field and payload types; the entry module's own
declarations are all emitted, as they always were, since an unreferenced `DECLARE` is part of the
document. So `IMPORT prelude` costs nothing in the artifact. `jl4/examples/catala/imports.l4` pins
both directions: two declarations emitted because the code reaches them, and — asserted by count,
since a golden can only show what is present — no third one from the stdlib.

**The library test is the module's basename against the embedded stdlib's own name list, not its
path.** The same prelude arrives as `jl4-embedded:/prelude.l4` when the binary resolves its
compiled-in copy and as a `file:` URI when `JL4_LIBRARY_PATH` points at a checkout; a path test
would call those two different things and both rigs are ordinary (l4-ide `CLAUDE.md` §3.1). The cost,
stated rather than discovered: a project file that shadows a library name — its own `math.l4` — is
classified as the library, so its helpers are not collected and a call to one is refused as an
unbound reference. Loud, not a wrong answer.

**One hazard the closure creates, and its refusal.** Two modules in the closure may each declare a
type of the same name. `l4 check` succeeds — they are distinct entities, told apart by unique, and
every use resolves to the right one — but the emitted Catala has one flat namespace, and the scan
that builds the artifact deduplicates structures by their L4 name. Measured on the binary that read
the closure but did not yet check this: exit 0, one `declaration structure Thing: data n content
decimal`, and two construction sites against it, one of them `Thing { -- m: x }`. `collisionCheck`
cannot see it — it reports when _distinct_ L4 names mangle to one Catala name, and here the L4
names are equal. So it is a `LowerError`, over the declarations the artifact needs and no others:
two modules in a large closure may both declare something the emitted code never reaches, and
refusing that would make importing a module a liability. Pinned by
`jl4/examples/catala/not-ok/duplicate-type-name.l4`.

**Not decided.** Whether an imported decision that is `@export`ed _in its own module_ should become
a scope here rather than a toplevel. Today only the entry module's exports become scopes, which
keeps §8.1.1's composition condition satisfiable without the author having to re-export a chain
across a module boundary.

#### 8.1.3 R1's reachability includes the directives — ANSWERED 2026-09-21

R1 prunes: "unreachable code is not emitted at all". It named one root, the `@export` set, and the
implementation rooted there and nowhere else. But R7 (§8.7) turns every `#EVAL`/`#ASSERT` into a
`#[test]` scope, and a test scope is emitted code. A definition named only in a directive's
**arguments** — a fixture value — was therefore never collected as a helper, and the directive was
dropped with the emitter's own internal-error text:

```
directive 3 did not become a Catala `#[test]` scope:
  `the ordinary household` is defined in this module but was not collected as
  a helper; that is a lowering bug, please report it
```

accurate about the symptom, useless about the cause. **Only directives whose arguments were
literals became test scopes.**

That is the wrong half to keep. Naming test data is how a rule over a record with a dozen fields is
tested at all — the alternative is writing the construction out again in every assertion, and a
corpus that did so would trade its fixture table for its tests. The miles-card corpus lost every
assertion that used one.

**Ruling.** The reachable set is rooted at the `@export`s **and** at the definitions named by the
directives R7 builds a scope from — `#EVAL`, `#EVAL TRACE` and `#ASSERT`. A `#CHECK`, a
`#TRACE`/contract and a `#ASSERT REFUSED` are skipped with a note, so they are not roots; rooting
there would emit toplevels nothing in the artifact references. Directives are read from the entry
module only, as R7 reads them: an imported module's directives are not this module's tests. A
fixture so collected is lowered as an ordinary R1 toplevel, whatever its arity — nothing new is
invented for test data, it was simply never collected. Only the entry module's exports become
scopes, so §8.1.1's refusal still applies inside a fixture: a fixture may take an exported
decision's result as a parameter, and may not call the scope itself.

The two closures are concatenated rather than rooted together, so that the export closure keeps the
order it had; `reach` fixes the order helpers are emitted in, and every existing golden depends on
it. Measured: all nine pre-existing goldens byte-identical.

**A second defect in the same code, found while fixing this one.** The skip note above quotes a
number, and that number counted the **emitted tests** rather than the directives — so every skip
after the first was labelled with the previous one's number, and because identical notes are
deduplicated before emission, the second such skip then **vanished** rather than appearing under
the wrong number. Measured on a five-directive probe: two skips, one note, and it named neither.
The wrong number is the visible half; a directive silently untested is the expensive one. The two
counters are now separate, and `fixtures.l4`'s last two directives are skipped on purpose so the
golden pins both halves.

### 8.2 R2 — `NUMBER` lowers to `decimal`; `integer` only where forced; `money` never inferred

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** §4.5 **[E]**. **Proposal.** As titled; coercions inserted at integer-demanding
positions; emit a lowering _note_ (comment) at each coercion. **Cost.** Emitted arithmetic reads
`decimal`-heavy; counts surface as `decimal of (number of …)`. **Against.** Type-inferring an
integer/decimal split from usage would read better, but risks silent semantic drift at division
(`integer / integer → decimal` in Catala, but L4 `NUMBER` division was already rational — the
drift is real only if we _chose_ integer). Money inference is rejected because cent-rounding
changes values (§4.5). **Not decided.** The future money-annotation surface and its relation to
`@desc` conventions and `currency.l4`.

**Addendum, 2026-08-16 (adversarial review): the promised note is now emitted.** It was not, for
the first three implementation sessions — `ECoerce` rendered as a bare `(decimal of e)` and the
notes block was empty, so a reader was given no signal that a representation change had been
inserted on their behalf. `CatRuleDef`/`CatTopdef` now carry `rdNotes`/`tdNotes`, collected by
scanning the lowered expression for `ECoerce` and written as `#` comment lines above the definition
(the emitter writes an expression on one line, so a comment _inside_ it is not available). The
`integer of` note says explicitly that the coercion **rounds** rather than refusing a non-integral
value — which matters most at `YMD`/`Date` on non-literal components, where an L4 `NUMBER` of
2000.5 becomes year 2001.

### 8.3 R3 — dates: native ops for `YMD`-style code, emitted day-arithmetic for lenient `Date`

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** The three-way divergence measured in §4.6 **[E]**: Feb 31 ↦ refusal (`YMD`) /
Mar 3 (`Date`) / abort-or-Feb 28-or-Mar 1 (Catala). **Proposal.** Map `YMD`-constructed
arithmetic to native Catala date ops under the default `AbortOnRound`; compile uses of lenient
`Date` to an emitted helper reproducing daydate's serial semantics in day-granular (unambiguous)
Catala; never emit `date round up/down` on the transpiler's own initiative. **Cost.** The helper
is ~20 lines of emitted Catala per module that needs it. **Against.** Choosing `date round down`
globally would be idiomatic Catala and _usually_ agree — but "usually" is precisely the class of
silent divergence a law-to-law bridge cannot carry; the Feb-31→Mar 3 vs Feb 28 disagreement is a
concrete counterexample. **Sub-question resolved by review evidence** (folded into the
proposal, still awaiting the same sign-off): refusal-values map to `#[error.message = "…"]
impossible` — it is first-class, message-carrying, and legal exactly where refusals occur (match
arms, whole bodies; §2.1) — not to an `optional` result, which would infect every downstream
type. The stdlib `Date` module supplies most of the helper surface §4.6 describes.

**Addendum, 2026-08-16 (adversarial review): the helper is built, and it is three lines, not
twenty.** Until this round the lenient constructor was a hard `LowerError` — honest, and disclosed
in the status header, but R3 was half-implemented. The emitted helper is

```catala
declaration l4_lenient_date content date
  depends on day_ content decimal, month_ content decimal, year_ content decimal
  equals (((Date.of_year_month_day of (integer of year_), 1, 1)
           + (((integer of month_) - 1) * (1 month)))
          + (((integer of day_) - 1) * (1 day)))
```

"1 January of the year, plus `month - 1` months, plus `day - 1` days". Adding months to a **1st**
can never round, so Catala's month-rounding policy — the thing that made a direct mapping
impossible — never applies, and no `#[date_rounding]` attribute is needed. Executed against both
languages on the four interesting shapes, which agree: `Date 31 2 1900` ↦ `1900-03-03`,
`Date 31 2 2020` ↦ `2020-03-02`, `Date 1 13 2020` ↦ `2021-01-01`, `Date 0 3 2020` ↦ `2020-02-29`.
`jl4/examples/catala/registry.l4` carries it as a live exhibit (29 February 2020 plus five years ↦
1 March 2025). The other arities of daydate's overloaded `Date` — from a serial number, a string, a
`DATETIME` — remain rejected, and the diagnostic now says which arity is the supported one. Note
that `day`, `month` and `year` are Catala keywords, so the parameter names carry `catIdent`'s
disambiguating underscore.

### 8.4 R4 — Mode B primary, Mode A as reference rendering; equivalence gate hardened

**ANSWERED 2026-08-16 — REVERSED from the proposal below.** Meng ruled: "Mode B, with extra
testing to harden." What this decides: Mode B (`UNLESS` → `exception`, `BRANCH` → label ladder)
is the **primary emission**; Mode A survives as the **reference rendering** — the comparator the
equivalence harness checks Mode B against, and the automatic per-construct fallback wherever an
equivalence check cannot be established (fallbacks are warned, never silent). The "extra
testing": the gate is not relaxed by the reversal, it is strengthened and made standing —
(a) exhaustive truth-table enumeration for boolean-domain rewrites; (b) boundary-grid `AgreeAt`
comparison scopes plus a `catala proof` pass (NoEmptyError/NoOverlappingExceptions) for the rest,
generalising the executed Appendix B instance; (c) every emitted module **carries its equivalence
test scopes**, so the check re-runs under the R9 harness on every validation, not once at
development time. An escape flag (`--boolean-only`) selects all-Mode-A output for consumers that
want it. The original proposal is retained below for the record; its "Against" paragraph is the
half Meng adopted.

**How the gate was built (2026-08-16) — the grid is exhaustive over atoms, not a boundary sample
over records.** Appendix B's executed shape drives an `AgreeAt` scope over seven hand-picked
`Applicant` records. `L4.Catala.Equivalence` keeps that shape — row structure, Mode A scope, Mode B
scope, `AgreeAt`, `#[test]` grid — but lifts the rule's _atomic conditions_ into boolean inputs and
enumerates all `2ⁿ` assignments to them. This is strictly stronger and strictly cheaper: both
renderings are built from the same atoms, so their agreement is a question about control flow and
not about what the atoms mean; and realising an arbitrary truth assignment needs no constraint
solving once the atoms are inputs. The emitted prose names each atom's source expression, so the
abstraction is legible rather than hidden. `n` is capped at 8 (256 rows); above the cap the rule
falls back to Mode A with the reason recorded, because an unchecked ladder is the one thing this
ruling will not ship. For a rewrite over a `content` variable the arms' values are stood in for by
pairwise-distinct decimal witnesses — sound because Catala's exception mechanism does not inspect
the value it selects, so the rewrite is uniform in the consequence type and distinct witnesses make
_which arm won_ observable. §10.3 records what this gate caught on its first day.

**Addendum, 2026-08-16 (adversarial review): what the gate checks, and what it does not.** The
paragraph above claims more than the grid delivers, and the difference matters to the kind of
reader — a regulator, a reviewer — this artifact is written for. Two limits, now stated in the
emitted prose as well as here:

1. **The atoms are lifted to boolean scope _inputs_.** So the grid decides a question about control
   flow — that the ladder's priority order reproduces first-match at this shape and arity — and
   never evaluates the atom expressions themselves. No assignment can exhibit an atom that
   _raises_, which is why §6.1's strictness divergence is handled in the lowering rather than left
   to the gate.
2. **The comparison scopes are freshly built from `provisoLadder`/`armLadder` and never mention the
   emitted rule.** Take a committed golden, flip one token in the shipped rule — `consequence not
fulfilled` to `consequence fulfilled`, which inverts a proviso — and the grid still passes,
   because it re-runs its own copies. The grid is a per-instance property test of the ladder
   _construction_; that the emitted text is well-typed is `catala typecheck`'s claim, and that it
   computes what L4 computes is the R7 `#[test]` scopes' claim. (Closing this properly means
   emitting an `AgreeAt` over concrete records that calls the real scope, with witnesses derived
   from the atoms — Appendix B's original shape. That needs a solver for the witnesses and is not
   built; saying so is the interim.)

**DISCHARGED as a design, 2026-10-30 (legalese/l4-ide#784; VERIFICATION-BACKEND-LOWERING-SPEC R-V10): the gate now calls the real emitted scope; executing it needs catala, which runs on nye and in CI's `catala-validate` job when a change touches the `catala` paths filter (Catala 1.3.0).**
For each exported decision whose rule is emitted as a ladder, `l4 export catala` looks for inputs that realise each combination of truth values of the ladder's cover points (`L4.Cli.Coverage`, called from `L4.Cli.CatalaWitness`), and emits, in place of the grid, `#[test]` scopes that call the emitted scope at those inputs and expect the value L4's evaluator computes there (`witnessBlockOf`, `L4.Catala.Lower`).
The inputs come from a fixed candidate set (each literal the atoms reach, one either side of it, zero, both Booleans, every constructor); the evaluator decides which combination each candidate realises, and each realised combination is tested at up to eight of its candidates, so a threshold is tested at its literal as well as either side.
z3 is used only to prove a combination impossible, and to find a witness when no candidate realises one, which the emitted prose then says.
A gate is used only when every combination is witnessed or proved impossible; otherwise, and always without a solver when some combination needs one, the ladder keeps the grid above (or Mode A past its cap), and the reason goes to stderr.
A gated ladder is not bound by the grid's cap of 8 atoms (gate limit: 12 cover points, counted in leaves; ruled, CROSSWORD, see "A standalone report" below).
The witness gates are emitted after every scope, under their own heading: a `catala-test-cli` block runs against the document up to the block, so a witness placed beside its rule called later-defined scopes as if they had no rules (measured: `statute`'s `QualifiesWitness5` answered false there and true at the end of the file).
Measured on nye with catala 1.2.1 and z3 4.16.0, on 2026-11-12, from `feat/l4-prove` at 891821034 plus the leaf-level change below (the figures of (a), (b) and (d) are from that build):
(a) the four goldens the grid covered (`benefit`, `bands`, `fixtures`, `statute`) are gated, and `node etc/validate-catala.mjs` passes 15 files, 529 tests, 0 failed;
(b) flipping `consequence not fulfilled` to `consequence fulfilled` in `benefit`'s shipped rule passes `clerk test` on the grid golden (4 tests, 0 failed) and fails it on the gated golden (94 tests, 14 failed);
(c) `many-bands.l4`, nine atoms, is gated at the ten combinations an income realises (28 witnesses), z3 proving the other 502 impossible, where before it fell back to Mode A;
(d) the audit's boundary mutant, `(e.income > 500000.0)` to `>=` in `many-bands`'s shipped rule, passed the one-witness-per-combination gate (22 tests, 0 failed) and fails this one (58 tests, 1 failed).
An edit that changes the answer only at inputs outside the candidate set is still not caught, and limit 1 above narrows rather than vanishes: the atoms are now evaluated, not lifted, but a witness is required to make every atom defined, so a raising atom is still not tested here.
The grid remains as the fallback.

**Cover points are the leaves of the rungs (2026-11-12; ruled, CROSSWORD, see "A standalone report" below).**
A cover point is a leaf of a rung: a condition that is not itself made of `AND`, `OR` or `NOT`, found by the ladder diagram and keyed as `l4 verify` and the wizard key it (`L4.Viz.AtomKey`).
So `a OR b OR c` is three cover points, a condition used in two rungs is one, an inert string in a conjunction is none, and a call to another rule (`qualifies OF h`) is one, whose conditions are not cover points, though the numbers in its body are among the candidates (corrected 2026-12-23: this said that its body is not read; `L4.Cli.Coverage` tries each input at those numbers, and `unread-values.l4` pins it).
A bucket is one combination of truth values of all the leaves, the full cross, and each is witnessed, proved impossible by the solver, or undecided with its reason.
This is a cross, not MC/DC: a pair of buckets that differ in one leaf and in the answer is in the table whenever both are realisable, but nothing here checks that such a pair exists.
Why leaves: a gate that counts a rung once tests an `a OR b OR c` exception at up to eight inputs in candidate order, and where one combination of the three owns the first eight inputs, a shipped rule that drops `b` or `c` passes.
Measured on `jl4/examples/catala/or-leaves.l4` (twelve constructors in front of an exception `a OR b OR c`) with catala 1.2.1: dropping `is publicly funded`, or `is dormant`, from the shipped rule passes the rung-level golden (48 tests, 0 failed) and fails the leaf-level one (144 tests, 8 failed).
The cross is `2ⁿ` in the leaves, which is why the limit of 12 counts them.
The decision is covered at rung level instead, exactly as before, with the reason in the emitted prose, when (a) the ladder diagram cannot break a rung down, (b) there are more than 12 leaves, (c) a leaf raises at an input where its rung is decided without reaching it, or (d) a bucket of the leaf cross is left undecided.
(c) is the one that needs a fixture: `(NOT x EQUALS 0) AND (10 DIVIDED BY x) GREATER THAN 2` is decided at zero by its first leaf, but the second raises there, so a leaf cross would put a reachable input in no bucket (`jl4/examples/catala/guarded-leaf.l4`: the decision stays at rung level and zero is still a witness).
Refined for a raise behind an earlier arm (decided by Claude 2026-11-25, pending Meng's review; found in review of the change for smucclaw/l4-ide#1094): (c) is worded within one rung, and says nothing of a condition that raises at an input an earlier arm has already decided, as `CONSIDER n WHEN 0 THEN 0 WHEN EXACTLY (1 DIVIDED BY n) THEN 1 OTHERWISE 2` does at zero, where the first arm answers 0 and the second arm's condition divides by zero.
The candidate search leaves such an input out of the cross, since it realises no bucket.
That loses nothing when another candidate, at which every condition gives a truth value, agrees with it on each condition L4 reaches there that gives one: that candidate takes the same arm, and its bucket is witnessed.
The conditions L4 reaches at an input are the cover points of each rung up to the one that settles the answer there, found by evaluating the rungs in order at that input: in a cascade, the first rung that holds; in a proviso chain (`c AND NOT d1 AND NOT d2`), the base when it does not hold, else the first proviso that does.
An `UNLESS` chain nests to the right, so ``n GREATER THAN 0 UNLESS `ten over` n GREATER THAN 5 UNLESS n EQUALS 0`` has two rungs, the base and ``(`ten over` OF n) GREATER THAN 5 AND (NOT n EQUALS 0)``, as its rung-level report prints them (`proviso not reached at zero` in `later-arm-covered.l4`), and every cover point of the second is compared wherever the base holds.
The proviso order is decided by Claude 2026-11-25, pending Meng's review, as the counterpart for provisos of the cascade order.
A cover point is mapped to its rung by its source span (`rungHolding`, `jl4-core/src/L4/Coverage/Rungs.hs`); one whose rung cannot be found is compared all the same, which can only make a decision not covered.
A condition L4 does not reach there is neither compared nor evaluated on its own: compared, it would lose covered rules in which a later arm's condition holds only at the left-out input, or holds there between the arm that answers and the one that raises, and evaluated, it can go over a limit where L4's answer does not.
In the rule above, zero is the only number the first arm takes, so no candidate realised the combinations in which the first condition holds, and a solver "proved" them impossible though L4 answers there; the `BRANCH` twin of that rule did so on `unstable` already.
Now `search`, after the guard for (c), evaluates the decision at each input it left out, in candidate order, and at the first one where L4 answers and no bucket a candidate witnesses agrees with it on the conditions it reaches that give truth values there, that level fails with a reason naming the input and the first condition that gives no truth value there (`lostAnswer`).
The leaf level then falls back to the rungs, checked the same way.
Where the rungs fail the same way, as they do when each arm is one rung, the decision is not covered (exit 3).
Where they do not, it is covered at rung level (exit 3), and the Catala gate is built at rung level: in `BRANCH IF n EQUALS 0 OR n EQUALS 100 THEN 0 IF 10 DIVIDED BY n GREATER THAN 2 THEN 1 OTHERWISE 2`, only zero makes `n EQUALS 0` hold, but a hundred makes the first rung hold as zero does.
An input at which L4 raises as well is still left out, since it has no answer to lose.
`jl4/examples/coverage-report/later-arm.l4` holds rules that fail so, with the raise in the condition, in an argument to a rule it calls, two rules deep, and in a `@nonexhaustive` rule it calls, a rule that only an input outside the candidates agrees with, a proviso chain whose second condition only zero makes true, and the rung-level case above; `later-arm-covered.l4` holds the controls that agree, among them `BRANCH IF n AT MOST 0 THEN 0 IF 10 DIVIDED BY n GREATER THAN 2 THEN 1 OTHERWISE 2`, where minus one takes the first arm, three shapes of a condition L4 does not reach in a cascade, and the `UNLESS` chain above.
Only the candidates that were tried are checked (decided by Claude 2026-12-23, pending Meng's review, after the step bound of legalese/l4-ide#1173): a candidate left out because it goes over the bound, because a count was spent (the search's, or the probe's), or because it holds a value that the probe found heavy, is not evaluated here, as it is not anywhere, and it may be cheap itself.
The adversarial pass found it (U1): a rule whose search count of 8 was spent on heavy candidates before the cheap candidate at z = 7 was tried, at which a later arm raises and L4 answers 1, reported 3984 candidates not tried and 8 buckets proved impossible, though L4 answers at z = 7 (the reproducer is in the session's scratch, not in the repository).
This is a limit of a check made only at the candidates tried, like the guard's, which the page says "misses an input that is not a candidate" (#1134), and no code is changed for it (decided by Claude 2026-12-23, pending Meng's review).
Where an input is checked, the rungs L4 reaches and the conditions compared are worked out first, and L4's answer there where no input that L4 tries agrees with it on those conditions, since where one does, nothing is lost whatever L4 answers; the exception is a rung or a condition that goes over the bound, below, where the answer is worked out whatever agrees.
Where that answer goes over the step bound it is not known whether L4 answers, so the decision is not covered at the leaf level, whatever the bound, and the reason names the input and the bound (`couldNotCheck`); `jl4/examples/coverage-report/later-arm-over-bound.l4` holds the rule (`heavy first arm`, run under `--max-steps 300`, and `very heavy first arm` at the default), whose rungs fail the same way, so that it is not covered, and which before this change was covered with the two buckets in which the first condition holds "proved impossible", though L4 answers there; its control, `heavy at zero, another input agrees`, stays covered.
The same holds where a rung, or a condition of a rung that L4 reaches, goes over the bound at the input and L4 answers there or goes over the bound too; where L4 gives no answer at the input, a rung or condition that goes over the bound does not matter, and the input is passed over.
A condition of a rung that L4 reaches can be one that L4 itself skips at the input, such as a later condition of an `OR` whose first condition holds; the check compares it all the same, evaluated alone, and it can go over the bound where L4 never evaluates it (the adversarial pass's C3, reached; a limit of the check, decided by Claude 2026-12-23, pending Meng's review: the decision then loses its leaf level, covered at rung level, though another input takes the same arm and nothing is lost).
The reason says that the condition takes more than the bound "to evaluate on its own", and not that L4 evaluates it; `a condition that L4 skips` in `jl4/examples/coverage-report/later-arm-compared.l4`, under `--max-steps 5000`, pins it.
A rung that goes over the bound in `rungsReached` is not reached in `l4 coverage` (argued, not proved: every route evaluates the rung first, in the candidate's own list or in the guard's, which leaves the candidate out), but it is reached in the Catala gate, where the candidate's own search has no bound and the check has one: a rule whose first rung takes about 175,000 steps at x = 0 gets no gate, a conservative result that leaves the emitted document right at x = 0 (the adversarial pass's E3; no fixture).
The evaluations of this check have a count of their own, `lostBudget` (decided by Claude 2026-12-23, pending Meng's review; it counted the answers that are none until the adversarial pass's X3 showed that the rungs and the compared conditions cost as much): L4's answer at an input, a rung, a condition that the comparison needs, each first worked out under `cheapSteps` (1000) steps; one that takes more than that is counted, whatever it gives, a value, none or over the bound, and after 8 in one search the check stops and fails at that level, with a reason that says how many evaluations were worked out and at which input the check was not made (`stoppedWhy`), and the decision is read at rung level, or is not covered where the rungs fail the same way.
An evaluation that takes 1000 steps or fewer is not counted.
A bound of 1000 steps or less has no first try and no count: each evaluation takes at most that.
Measured 2026-12-23 (X3), `l4 coverage`, no flag, `/usr/bin/time -l`, one `l4` at a time: the adversarial pass's c4 (238 of 578 candidates with x even, and at each a condition that L4 does not evaluate counting 45,000 months, about 94,000 steps) was killed at 120 s on the build before this change (load not named), and takes 19.5 s and 278 MB now, at rung level, with the check stopped after 8 (load 4); its cut-down without the unread input, 14 candidates, took 14.4 s against 2.4 s for its control (the adversarial pass, load not named), and takes 4.4 s against 0.3 s now (load 4); the fixture `slow compared conditions` of `later-arm-compared.l4` took 7.0 s on the build before and takes 4.0 s now, against 0.8 s for its control (load 14 to 16).
Measured 2026-12-23, `l4 coverage`, no flag, `/usr/bin/time -l`, one `l4` at a time, the load not recorded (wall time, peak resident size): with 1024 of 4096 candidates raising and an answer of about 85,000 steps at each, the build before this change ran past 120 s (killed), and this one took 0.4 s and 79 MB (another input agrees, so no answer is worked out); with 2058 of 2401 candidates raising, no input agreeing, and an answer that raises after about 85,000 steps at each, a build without the count ran past 120 s (killed), and this one took 8.7 s and 267 MB, with the check stopped after 8; the same decision with an answer that raises at once took 0.3 s and is covered, as before (`probe/R1c.l4`, `probe/R2a.l4`, `probe/R2-cheap.l4` of the session's scratch, not kept in the repository).
The Catala gate sets no step bound for its searches, which run under the evaluator's own limits as they always have, but this check has a bound of its own there (`ceLostBound`, `stepBoundDefault`, 100000 steps), with the same first try and count (decided by Claude 2026-12-23, pending Meng's review, after the adversarial pass's X2).
Without it, `l4 export catala` of a rule whose answer counts 460,000 months and then divides by zero, at each of 81 inputs at which a condition raises and none agrees (about 10 s each), was killed at 120 s and 2.1 GB (the adversarial pass, load not named); it takes 1.8 s and 266 MB now, and 3.2 s on `jl4/examples/coverage-report/later-arm-slow-gate.l4` (load 8 to 12), whose first rule takes about 150,000 steps and raises at each of 81 inputs (the build before this change was killed at 40 s on it), with its control, a rule whose answer raises at once, unchanged.
Where the check goes over the bound, or its count is spent, no gate is built at the leaf level for the rule (a gate is built at rung level where the rungs pass, and none where they fail too, as for `later-arm-slow-gate.l4`) and the reason names the input and "the Catala export's own bound for this check", which is not `--max-steps`, since the export has no such flag; the result does not say that an answer is lost, so the rule is not vetoed as `lostWhy` vetoes it, and keeps what a rule without a gate keeps (the exhaustive grid, or the plain boolean rendering past 8 conditions).
`l4 coverage --max-steps none` is the user's own "no bound", and gives the check none and no count.
An input outside the candidates at which a condition raises is not seen, and can still leave a bucket wrongly proved impossible, because the bucket script asks for every condition to be defined (`lowerAtoms`, `jl4-core/src/L4/Prove/Lower.hs:785`).
Found and not fixed: a first arm `n EQUALS cap`, with `cap` defined as `3 TIMES 5`, and a second condition that divides by `n MINUS cap`; 15 is not a candidate, and the two buckets in which the first condition holds are proved impossible, though L4 answers 0 at 15.
The Catala gate shares `search`, so it builds no gate for a decision that fails so, and says why on stderr; the lowering then emits the short-circuiting reference rendering instead of the ladder (`loLadderVetoes`), as `strictnessVeto` does for a later condition whose own text divides, takes a modulo or builds a date.
Where the raise is in a rule that the later condition calls, `strictnessVeto` does not see it, so this changes the emitted document from the ladder to the reference rendering (`jl4/examples/catala/raising-helper.l4`).
The check sees a raise that a candidate shows and with which no candidate agrees in L4's order; an `UNLESS` clause that divides in a helper rule is not caught (a rule `x GREATER THAN 0 UNLESS `ten over` x GREATER THAN 5` where `ten over` divides 10 by x: the gate agrees at x = 0 with x = -1, which fails the base condition, but Catala evaluates the exception before the rule it is an exception to, and the emitted ladder aborts at x = 0 where L4 answers FALSE; found by the adversarial pass as P1, and unstable emits the same, by reading), which is R4's subject, the export's strictness check following calls, and is not fixed here.
Where the gate is built because another candidate agrees, the ladder is shipped with it, as before (the control in `raising-helper.l4`), and where only the rungs agree, the gate is built at rung level (`zero or a hundred` there).
`strictnessVeto`'s premise, that Catala evaluates every rung's condition, does not hold for the ladder of a cascade, in which each arm is an exception to the arm after it, so that Catala reaches a later arm's condition only where no earlier arm applies.
Measured 2026-11-25 with catala 1.2.1, through `etc/validate-catala.mjs` over each emitted document with one test scope added at zero: the ladder shipped for `guarded band` in `raising-helper.l4`, whose later condition calls a rule that divides by the input, answers 0 at zero, as L4 does; so do the ladder that this change replaces there for `reciprocal band`, and a ladder written by hand with the division in the later condition's own text.
The controls: the same test with a wrong answer fails, and a division by zero on its own raises.
So for a cascade both vetoes refuse a ladder that answers as L4 does there, and the reference rendering they emit instead answers so too.
For a ladder from provisos the premise holds, measured the same way on 2026-11-25: in ``DECIDE `is eligible` n IF n GREATER THAN 0 UNLESS `ten over` n GREATER THAN 5 UNLESS n EQUALS 7``, where `ten over` divides 10 by `n`, L4 answers FALSE at zero, but the emitted ladder aborts there with a division by zero, whichever answer the added test expects, while the same document passes `clerk test` at minus one.
That ladder is shipped, because its gate is built (minus one agrees with zero on the base, the one condition L4 reaches there) and `strictnessVeto` does not see the division in the rule the proviso calls; `unstable` emits the same document, byte for byte, so this predates the change for smucclaw/l4-ide#1094, and it is not fixed here.
Whether to narrow either veto to the shapes that are not cascades, or to extend them to such a proviso, is not decided here.
The stderr note on a decision with no gate now says the reference rendering is emitted wherever either veto refuses the ladder; it said "its ladder keeps the exhaustive grid" whenever there were at most eight conditions, which is not true of a ladder `strictnessVeto` refuses.
Every witness input of the rung-level gate is a witness input of the leaf-level one, because the candidates and the eight-per-bucket cap are unchanged, and a bucket of the cross is a refinement of a bucket of the rungs.
The search is backend-neutral and lives in `L4.Cli.Coverage`; `L4.Cli.CatalaWitness` is the Catala adapter over it, and asks the engine to give way to the rungs whenever a leaf bucket is undecided, since the lowering needs every combination decided.

**A standalone report: `l4 coverage` (2026-11-12; ruled, TALLYSTICK and CROSSWORD).**
Replaced in part on 2026-12-29 (Meng, deciding that `unstable` takes `main`'s `l4 coverage`): TALLYSTICK items 4 to 6 and CROSSWORD items 1 to 4 below no longer describe the command, whose report is now `LSP.L4.Analysis.Coverage` and `doc/concepts/reviewing/coverage.md`; the engine described here still serves the Catala witness gate (`L4.Cli.CoverageEngine`).
Meng accepted this on 2027-01-01, with a table of what each of the seven items ruled and what holds now.
The search above needs no Catala, so `l4 coverage FILE` prints it for any file: per decision, the cover points with their source spans, a table of the buckets (a `T`/`F` per cover point), the first input that realises each witnessed bucket and L4's answer there, the buckets the solver proved impossible, and the buckets neither reached nor proved, each with its reason.
It ends with a coverage line in the style of `l4 explore`, which says in capitals what was not done (`UNDECIDED`, `AT RUNG LEVEL`, `NOT COVERED`, `NOTHING COVERED`), and the limits are in `--help` and in `doc/concepts/reviewing/coverage.md`.
The decisions are every top-level `DECIDE` of the file that branches on a condition, or those named with `--decision`: the rungs of an `UNLESS` chain or of a `BRANCH`, an `IF` or a literal `CONSIDER`, else the body of a BOOLEAN decision as one rung (`L4.Coverage.Rungs`, which the Catala lowering reads its ladder shape from too).
A bucket whose inputs give different answers says so and shows an input for each answer; an input that no condition reads is tried at the same candidates as any other input of its sort, no bucket depends on it, and the report names it.
Corrected 2026-11-25; this corrects the description, and does not change a ruling: the sentence above used to say that such an input "is tried at one value", the `--help` footer said "tried at one value only (zero, for a number)", and the report's line said "tried at one value only", which holds only for a number where no cover point reaches a number.
What the search does, read at `search` in `L4.Cli.Coverage`: every parameter, read or not, is tried at `sampleValues` (`jl4-core/src/L4/Prove/Lower.hs:2833-2834`, over `samplesOver` at `:2918`), which gives a number 0 and each literal reached in lowering the cover points, with one either side of each (`obLiterals`, collected at `:570`, so a literal in the body of a rule a cover point calls counts, and one in the result of the decision's own arm does not); a BOOLEAN `TRUE` and `FALSE`; a DATE the dates that the page lists under Dates; and a datatype every constructor over its fields' samples, to depth 2, every combination while there are at most 256 and past that a diagonal that still uses each sample of each field.
`samplePointsUpTo` (`jl4/app/L4/Cli/Prove.hs:1346-1355`) combines them, every combination while there are at most 4096 (`candidateLimit`), the first parameter varying fastest, and past that 4096 spread across them; a bucket keeps the first 8 that realise it (`perCombination`), and a bucket that none realises takes the solver's model as its witness (`viaSolver`), so the footer's "the witnesses do not depend on the solver" is corrected with it, as is the module header of `L4.Cli.Coverage`, which said the same.
When one parameter's sort has no sample within depth 2 (at depth 0 a datatype keeps only its constructors without fields, so a record whose field is a record whose field is a record with fields has none), `samplePointsUpTo` returns no candidates at all (`any (null . snd) vars`), for every parameter, a BOOLEAN included, and every bucket takes the solver's witness, or is undecided when no solver is found; that is described here and in the footer and the doc page, not changed.
The footer, the report's line (now "tried at the same values as the other inputs, so the answers below may vary with them", as Meng ruled on card R1 of the Coverage Fix Rulings bench; the `inputsNoConditionReads` key is unchanged) and `doc/concepts/reviewing/coverage.md` now say this; the new wording is decided by Claude 2026-11-25, pending Meng's review.
`jl4/tests-cli/CliTest/Coverage.hs` holds it with `jl4/examples/coverage-report/unread-values.l4`, whose condition calls a rule that compares with 50: the number that no condition reads is tried at 0, 50, 49 and 51, and the BOOLEAN that no condition reads at both values.
Exit statuses: 0 every decision at leaf level with every bucket witnessed or proved impossible; 1 the file does not check or `--decision` names nothing; 2 some bucket undecided; 3 none undecided but some decision at rung level or not covered, or nothing covered at all, so that a run over a file with no conditions is not read as complete.
Refined for smucclaw/l4-ide#1096 (decided by Claude 2026-11-25, pending Meng's review): a bucket at one of whose witnesses L4 raises an error stays undecided, as before, and its reason now quotes the error and names that witness's inputs (`L4 raises an error at d = 0, m = 3, y = 0: "DATE_FROM_DMY produced an invalid date from day=0, month=3, year=0"`); a refusal at a witness is not changed here.
Only an error that a rule's author can cause is named, as `l4 prove` decides it (`evalExprIn`): an internal error of the evaluator, such as the safe mode's refusal of a `FETCH` (`jl4/tests-cli/fixtures/coverage/io.l4`), is not, and its row says what it said before, that L4 produced no value (decided by Claude 2026-12-23, pending Meng's review, after the adversarial pass's W1); `DATE_FROM_DMY` of a day, a month or a year that is not a whole number is named, as `l4 prove` does.
A constructor value with more than one argument is named in parentheses there (`a = (Account OF 1, 0)`), so that its fields do not read as more inputs, and a decision with no inputs names none (`L4 raises an error: "…"`); `jl4/examples/coverage-report/witness-inputs.l4` holds both.
The witness rows and the `--json` inputs print a value as before.
A rule that calls itself without end at a witness stops at the step bound, which is on by default (#1173), and the answer at that witness is left out of its bucket, which the report says; with `--max-steps none` it raises "Stack overflow" when it adds to the answer of its own call, and the bucket is undecided, and when its answer is the answer of its own call a limit that the run sets (`--eval-timeout`, `--max-eval-memory-mb`) stops it, and the decision is not covered, since no command reads an answer off an evaluation a limit stopped (`specs/todo/UNKNOWN-EVALUATION-SPEC.md`, the extension of 2026-11-21, choice 2); probed 2026-11-25 on the build before the step bound, and again 2026-12-22 on the build with it (the second rule did not stop in 9 minutes at `--max-steps none`).
It used to read "L4 produced no Catala-renderable value at a witness", which named neither and mentioned Catala to a run that asked for no export; where L4 raises, it no longer does.
The wording is still printed where a witness's answer is a refusal, or L4 computed an answer that the gate cannot write as Catala (`L4.Cli.Coverage`, `answerAt`), which this change does not touch.
Where L4 raises at a witness, the gate's message on stderr (no gate) and the note in the emitted document (a gate that falls back to the rungs, `wgRungNote`) quote the error like the report does, so the document `l4 export catala` prints changes in that note alone, and its stderr in that message; `jl4/examples/catala/raising-witness.l4` pins both, and its golden passes `catala typecheck`, `catala proof` and `clerk test` (catala 1.2.1).
`--json` writes the same report to standard output and the coverage line to standard error; `--all` lists every witness and every impossible bucket, which the text report otherwise caps at sixteen.
A decision that reads an `ASSUME` is not covered, since an input cannot supply one, and a body wrapped in `WHERE` or `LET` is covered only if it is BOOLEAN.
Refined for smucclaw/l4-ide#1094 (decided by Claude 2026-11-25, pending Meng's review), on the shapes of rung listed above: in a decision that is not BOOLEAN, a `CONSIDER` body has one rung per `WHEN`, the scrutinee `EQUALS` the arm's number, text, option without fields, or `EXACTLY` value (`considerRungs`), so `CONSIDER p WHEN basic … WHEN pro … OTHERWISE …` gets the cover points of the `BRANCH` it stands for; the `OTHERWISE` may be left out (when the `WHEN`s list every option, the solver proves "none of them" impossible; when they do not, L4 raises at an input that none matches, and that bucket is undecided, whether or not the rule is marked `@nonexhaustive`).
A text arm gets its rung, but the lowering refuses text (`sortOf`, `jl4-core/src/L4/Prove/Lower.hs:862`), so a `CONSIDER` over text is not covered, with the reason `out of fragment: STRING …`, as any decision is that has an input of type STRING or LIST, read or not, or a condition that works on text (each probed 2026-11-25; dates are read since #1134, and a decision with a DATE input is covered); the `--help` footer and `doc/concepts/reviewing/coverage.md` say so, and do not list text among the shapes covered.
So is a decision with a `MAYBE` input, or one of any other type that takes a parameter, and a `CONSIDER` with a `WHEN NOTHING`, with a reason that starts `out of fragment: the parametric type`, since `sortOf` refuses every applied type (`:886`), and `datatypeSort` every declared type with parameters (`:1001`); the footer and the page say that too (probed 2026-11-25).
Before, such a decision was counted among those with no condition to branch on, and a literal `CONSIDER` there was covered only at rung level, because its rungs carried the type of the whole `CONSIDER`, which the ladder diagram refuses, and every cover point spanned the whole `CONSIDER`; each rung now carries the type BOOLEAN and the span of its `WHEN`.
A `CONSIDER` with a `WHEN` that takes an option's fields apart, a pattern inside a pattern, a `WHEN` that gives a new name to what it matches, or an `OTHERWISE` before its last arm is reported as not covered, with a reason that names the `CONSIDER` and the arm (exit 3).
A BOOLEAN decision's `CONSIDER` is read as before: a literal one has one rung per `WHEN` (`litConsiderArms`), each spanning the whole `CONSIDER`, and any other is one rung, which the ladder diagram breaks down.
The Catala lowering does not read the new shape: `ladderAtoms`, `cascadeArms` and `litConsiderArms` are unchanged, so `l4 export catala` is too.
`jl4/tests-cli/CliTest/Coverage.hs` pins the reports that matter as goldens (`jl4/examples/coverage-report/expected/`) and each exit status.

TALLYSTICK, ruled 2026-11-12 by Meng (typed "BANNETON TALLYSTICK" in session GM): the six choices above, as printed in the example run of 2026-11-12.

1. The verb: `l4 coverage FILE`.
2. The flags: `--decision NAME` (repeatable), `--all`, `--json`, `--timeout SECONDS` (default 10) and the fixed-clock flag `--fixed-now`.
3. The exit statuses 0, 1, 2 and 3 as above, with precedence 1 over 2 over 3.
4. The text layout: the cover points with their spans, a `T`/`F` table of the buckets, the first witness of each and L4's answer there, and the impossible buckets capped at sixteen unless `--all`.
5. The closing coverage line, in the style of `l4 explore`.
6. The limits in the `--help` footer, as that footer was printed in the example run.
   Its sentences on the candidates, on the solver's witnesses and on the inputs no condition reads were reworded on 2026-11-25 to say what the search does; that corrects the description, not this ruling (see "Corrected 2026-11-25" above).

CROSSWORD, ruled 2026-11-12 (21:59Z) by Meng, who typed the word in session GM in one message with other sessions' words: the four items that stood as assumed after TALLYSTICK, as built.

1. The cover points of a decision are the leaves of its rungs, keyed by `L4.Viz.AtomKey`, and a bucket is one combination of all the leaves, the full cross, not MC/DC.
2. The limit of 12 counts leaves.
3. The decision is covered at rung level instead when (a) the ladder diagram cannot break a rung down, (b) there are more than 12 leaves, (c) a leaf raises at an input where its rung is decided without reaching it, or (d) any bucket of the leaf cross is left undecided.
4. The row for a bucket whose inputs give different answers, and the line that names the inputs no condition reads, with its paragraph in the `--help` footer and its `inputsNoConditionReads` key in the JSON report.
   The line's words in brackets and the paragraph's first sentence were reworded on 2026-11-25, since "tried at one value only" was not what the search does; the line, the paragraph and the key stand as ruled (see "Corrected 2026-11-25" above).

**Addendum: (b)'s `catala proof` pass is now run — partially, and the partiality is the point.**
`etc/validate-catala.mjs` gained it as layer 2 of three. What it buys is `NoOverlappingExceptions`:
the ladders are built as a **linear** chain precisely so two rungs can never both win, and this is
the only thing in the pipeline that would notice a future edit to `armLadder`/`provisoLadder`
making them siblings again — the agreement grid cannot, because it exercises the same builder.
Verified to bite: a hand-written pair of sibling exceptions is reported as "At least two exceptions
overlap for this variable", with a counterexample. Two limits, recorded rather than papered over.
`catala proof` reports through **warnings** and exits 0 even when it finds something, so the
harness greps its output rather than trusting the exit code. And its `NoEmptyError` half is **not**
enforced: Z3 cannot encode our structures ("[Z3 encoding] EStruct unsupported" on `statute`) and
reports "might return an empty error" for scopes that demonstrably cannot (`tariff`'s test scopes),
so enforcing it would fail on correct output. Those are printed as notes on the OK line.

_The proposal as originally drafted:_

**Evidence.** §4.4's truth-table argument; §4.11's VC-content argument **[E]**. **Proposal.**
v1 ships Mode A (pure boolean/if-else emission — always total, semantics-identical by
construction). Mode B — `UNLESS` → `exception`, `BRANCH` → label ladder — ships behind a flag
only once each rewrite carries a machine-checked equivalence (truth-table enumeration for
booleans; Z3 VCs for the emitted form). The check's shape is now executed once **[E]**: an
emitted `AgreeAt` scope comparing both renderings, driven over the rule's decision boundaries,
`all_agree = true` under `clerk test` (§4.4). **Cost.** Mode A output is less idiomatic Catala and
gives the proof plugin nothing to do. **Against.** Shipping Mode B first would maximise the demo
value (provisos that _look_ like provisos, VCs that prove non-overlap) — but an unverified
semantic rewrite in a legal transpiler is the one bug class this project exists to prevent.
**Not decided.** Whether Mode B extends to `CONSIDER` arms (ordered-match → priority ladder).

### 8.5 R5 — higher-order code survives only by combinator absorption

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** Catala function arguments are data-only; no lambdas **[E]** (§2); every L4 prelude
combinator has a Catala binder-form counterpart **[E]** (§4.7). **Proposal.** Recognise
applications of the known prelude combinators with literal-lambda (`GIVEN … YIELD`) or
named-function arguments and emit the binder form; reject every other higher-order use.
**Cost.** A helper that abstracts over a predicate dies even when all its call sites are
concrete. **Against.** Defunctionalisation could rescue more programs, but produces enum-dispatch
Catala no lawyer should read; the OpenFisca precedent (reject general application) held up.
**Not decided.** Whether named top-level functions may be passed into scope-call `context`
overrides (Catala supports it **[E]**; no L4 corpus demands it yet).

### 8.6 R6 — recursion is rejected; no automatic fold synthesis

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** Catala rejects all recursion and recursive types **[E]** (§2). **Proposal.**
Reject, with a diagnostic that names the cycle and suggests the fold/combinator rewrite; do not
attempt automatic synthesis. **Cost.** The `CONSIDER … FOLLOWED BY`-style recursive idiom in
existing corpora must be hand-rewritten to combinators before it can export. **Against.**
Catamorphism synthesis for the structural-recursion subset is a known technique and would widen
the fragment — but it moves the transpiler from "structure-preserving" to "program-synthesising",
a trust boundary this spec declines to cross in v1. **Not decided.** A lint ("this recursion is
fold-shaped") that could ship earlier than any rewrite.

### 8.7 R7 — tests: one `#[test]` scope per `#EVAL`/`#ASSERT`, L4 evaluator as oracle

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** Catala's test population is `#[test]`-keyed; expected outputs live in
` ```catala-test-cli ` blocks maintained by `clerk test --reset` **[E]** (§2); OpenFisca's
round-trip tiers **[E]** (§1). **Proposal.** As titled; the harness populates expected blocks
from L4 `#EVAL` results (not from `--reset`, so the _oracle is L4_, and a mismatch fails rather
than self-accepts); document the three-tier claim ladder verbatim from the OpenFisca doc.
**Amended by review:** expected blocks use `$ catala test-scope T -F json` (JSON output;
optionally `--input` for JSON inputs), because human rendering diverges (`1,000.0` vs `1000`
**[E]**) while JSON carries exact rationals — the canonicalisation pass shrinks to JSON value
comparison. **Cost.** JSON expected blocks are less human-legible than the pretty renderer's;
mitigate by emitting a human-format block _alongside_ as documentation, excluded from the oracle
comparison. **Against.** Using `clerk --reset` then diffing
against L4 would be less code but inverts the oracle. **Not decided.** Whether `#ASSERT`
failures should also emit as Catala `assertion`s inside the test scope (runtime-checked both
sides).

**Addendum, 2026-08-16 (adversarial review): the human-format companion is now emitted, and it is
L4's rendering.** The Cost paragraph's mitigation had not shipped; only the JSON block existed.
Each filled test block is now followed by one line of **prose** — "L4 computes that as: `1000`." —
deliberately not a second ` ```catala-test-cli ` fence, so `clerk test` has nothing extra to
compare and the block stays documentation. The rendering is L4's own (`prettyLayoutNF`) rather than
Catala's pretty printer: L4 is the oracle, and reproducing Catala's format would mean running
Catala to find out what to expect, which is the self-comparison R7 exists to avoid. That it differs
from Catala's rendering (`1,000.0`) is the disclosed fact, not a defect.

**Addendum: a false `#ASSERT` now warns.** R7's oracle is L4, so an `#ASSERT` that is FALSE in L4
is transcribed faithfully as `{"result":false}` and `clerk test` duly passes on it — which reads,
to anyone scanning the run, as "the source's assertion holds". It does not. The block is still
emitted (agreement is what R7 tests), but the CLI now says on stderr, and in the emitted notes
block, that the assertion behind it is false in L4 itself. The "not decided" question above —
whether `#ASSERT` failures should also emit as Catala `assertion`s — is untouched.

### 8.8 R8 — the literate envelope is emitted from inert scaffolding and `§` structure

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** §4.9 **[E]**. **Proposal.** `§`/`§§` → `#`/`##` headings; inert scaffolding lines
and `@ref` citations → law-text prose immediately preceding the corresponding fence; modules
lacking any scaffolding emit minimal headings only. **Cost.** Emitted prose duplicates content
that lives in L4 comments — a drift surface if the L4 source evolves (mitigated: emission is
regenerable, never hand-edited). **Against.** Emitting bare code would be simpler and
loss-free computationally; but it forfeits the weave — the single most demo-legible artifact
this bridge produces. **Not decided.** `@ref-src` URL → Catala heading `@p.NN` page-reference
syntax alignment.

### 8.9 R9 — validation harness: optional-when-present, never a dependency

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** The repo's standing rule that optional external evidence must not become a build
dependency (the `validate-dmn.mjs` posture toward dmnmd); no OCaml toolchain exists on the
reference machine **[E]** (checked 2026-08-16). **Proposal.** `etc/validate-catala.mjs`: locate
`catala`/`clerk` on PATH or via `CATALA_EXE`; run `typecheck` + `clerk test` over emitted goldens;
skip silently when absent; CI job optional and non-required. First deliverable — **done
2026-08-16**: a local toolchain built from the cited commit. Recipe (macOS arm64, ~15 min; the
published release binaries are Linux amd64 `.deb` only): `brew install opam; opam init --bare -n;
opam switch create catala 5.2.1; opam install /path/to/catala-checkout/catala.opam -y
--confirm-level=unsafe-yes` (the flag lets opam brew gmp and friends); optionally
`opam install …/catala-proof.opam` the same way for z3 proof support. Binaries land in
`~/.opam/catala/bin`; invoke via `opam exec --switch=catala --`. Upstream's release policy makes
the pin meaningful: syntax breaks only on major versions (§2.1). **Cost.** Local
runs without the binary prove less; reviewers must know the tier they're seeing. **Against.**
Vendoring a catala binary in CI as _required_ would catch more — and would couple our merge
queue to a foreign toolchain's availability, which §1.2-style precedent forbids. **Not
decided.** ~~Whether the golden corpus stores emitted `.catala_en` files (reviewable diffs) or
regenerates them per-run (no drift)~~ — settled by the implementation below: **stored goldens**,
matching `l4 openfisca` golden practice, with `jl4/tests-cli/Main.hs` pinning them so drift is a
test failure rather than something the optional harness has to notice.

**Landed 2026-08-16 — `etc/validate-catala.mjs` **[E]**.** Discovery order is
`CATALA_EXE`/`CLERK_EXE` → PATH → `opam exec --switch=$CATALA_OPAM_SWITCH` (default switch
`catala`), which is what makes it run unattended on this machine, where the binaries are in an opam
switch and not on PATH. Two layers, and the second is the one that matters: `catala typecheck` per
file, then a single `clerk test` over the directory, re-running every `#[test]` scope against the
L4-computed expected blocks (R7) and the Mode A/B grids (R4) — §10.3 is the standing argument for
why typecheck alone would not have caught the bug that mattered. Behaviours verified both ways:
with the toolchain (`node etc/validate-catala.mjs` → typecheck ×6 + `clerk test` 32/32, exit 0),
with PATH stripped (one `skipped: no catala toolchain …` line, exit 0), and on a deliberately
ill-typed file (per-file diagnostic, `clerk test` not run, exit 1).

One implementation note that is not obvious: a module's `> Module Name` must equal the capitalised
basename of the **file it is in**, but the goldens are named after their L4 sources
(`flat-tax.catala_en` declares `Module FlatTax`). The harness therefore stages each golden into a
scratch directory under the name Catala wants — which is also where `clerk start` writes its
`clerk.toml` and `_build`, so the repo is never written to.

#### 8.9.1 R9's harness gains a way to fail, and a place to run — 2026-09-08

R9 got "never a build dependency" right and left two holes, both found while closing smucclaw#958.

**It could not tell a pass from a no-op.** Every absent-toolchain path printed one line and exited
0, which is correct on a laptop with no OCaml and indistinguishable from success anywhere else.
`CATALA_CHECK_REQUIRED=1` now turns those paths into exit 1 — including the "no `.catala_en`
goldens found" path, which is the same failure wearing a different hat. This is exactly the
`KIE_CHECK_REQUIRED` / `CAMUNDA_CHECK_REQUIRED` pattern the DMN engine job already uses, and for the
same stated reason: a harness that skips must not report green.

**It ran nowhere.** `grep -rn catala .github/` returned **nothing** at `6e9b57bb`: the harness had
never been wired into CI, and **no paths filter named Catala at all**.

Be precise about what that did and did not mean, because the first draft of this paragraph
overclaimed it and an adversarial re-check caught it. Two of the three Catala paths were reached by
blanket globs: the emitter under `jl4-core/src/L4/Catala/` matched the `haskell` filter's
`**/*.hs`, and `etc/validate-catala.mjs` matched the `typescript` filter's `**/*.mjs` and `etc/**`.
Neither of those jobs runs Catala over anything, so the harness still never executed — but the
files were not invisible. **`jl4/examples/catala/**`is the path that matched nothing at all**, and
that is the real hole: a PR hand-editing a`.catala_en`golden, or adding a`.l4` under that
directory, ran **no Catala-aware job** — only the four unfiltered ones (`changes`,
`corpus-goldens`, `repo-wide`, `nix-check`) — and merged green, with the `expectGolden` drift check
then failing on somebody else's branch. Same failure class as the corpus-goldens job, and the
filter is the fix.

A `catala-validate` job runs `node etc/validate-catala.mjs` under that filter.
**State plainly what it is worth.**
Written first, the job ran on ubuntu-latest with no OCaml `catala`: the step printed SKIP and exited 0, and a green tick was _not_ evidence that Catala accepted anything.
With legalese/l4-ide#918 (the carry of #786) the job installs Catala 1.3.0 and `catala-proof` through opam (cached by version) and sets `CATALA_CHECK_REQUIRED=1` whenever the `catala` filter matches: the emitter under `jl4-core/src/L4/Catala/`, `jl4/app/L4/Cli/Catala.hs`, `jl4/tests-cli/CliTest/Catala.hs`, `jl4/examples/catala/**`, the harness, or the workflow file.
On such a PR a green tick means every golden passed `catala typecheck` and `catala proof`, and `clerk test` ran every test the goldens declare and passed them.
A missing toolchain, or a test count that differs from the goldens', is a failure there, not a SKIP.
A PR that matches only the `haskell` filter still runs the job, installs nothing, and the harness prints SKIP; that tick is not evidence about Catala.
The job header in `.github/workflows/pr-checks.yml` says which Catala and why it is not the 1.2.1 release.

### 8.10 R10 — `TYPICALLY` on an exported decision's parameter becomes `context`

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** `TYPICALLY` is landed metadata: literal-only, type-checked
(`TypeCheck.hs:1268-1306`, `27cd4770` **[E]**); Catala `context` gives caller-overridable
defaults with exception priority **[E]** (§4.4). **Proposal.** A `TYPICALLY v` on a `GIVEN`
parameter of an `@export` decision lowers that parameter to `context` (in-scope `definition` =
`v`) instead of `input`; non-exported helpers ignore `TYPICALLY` (Catala toplevels have no
default slot). **Cost.** Divergence in _caller-omission_ behaviour: an L4 caller must still
supply the argument (metadata is inert), while a Catala caller may omit it — the emitted artifact
is more permissive than its source. This is disclosed in the emitted doc header. **Against.**
Emitting `input` everywhere keeps the two artifacts' call surfaces identical; but it discards the
one place L4 metadata could become executable semantics, and wizard-style consumers of the
emitted `json_schema` _want_ the defaults. **Not decided.** Whether L4's own semantics should
follow (that is `TYPICALLY-DEFAULTS-SPEC.md`'s question, not this spec's).

**Extended** (`TYPICALLY-ONE-BEHAVIOUR-SPEC.md` T5, W9, re-built on `feat/typically-w9r`, not merged).
The same lowering applies to a section `GIVEN` that an exported decision reads: the scope variable is a `context` with an in-scope `definition` of the default, and a note says so.
A `TYPICALLY` on an `ASSUME` that an exported decision reads is only noted: the variable stays the plain `input` it was, and the notes block and standard error say that the default was dropped (bench card N550, accept option A, 2026-12-04; see that spec's T5 record).
A `TYPICALLY` on a **record field** has no Catala form, because a structure's fields carry no defaults; it is dropped and the notes block says so.
The sentence "a Catala caller may omit it; an L4 caller may not" is still what the note says for a rule's own `GIVEN`, and is not repeated for a section `GIVEN`, because since W3 an L4 evaluation takes a section `GIVEN`'s default too.

### 8.11 R11 — uninspected strings are dropped with a warning; string computation is rejected

**ANSWERED 2026-08-16 — as proposed.**

**Evidence.** Corpus measurement (§10.1) **[E]**: the seed corpus's STRING population is the
OpenFisca `period IS A STRING` plumbing convention (5 of 10 files) plus opaque identity fields
(`name IS A STRING` in `roles.l4` and in BNA's `PersonProfile`); zero string _computation_
anywhere in the measured corpora. Catala has no string type at all (§2). **Proposal.** A
string-typed field or parameter whose every use is storage or pass-through (never an argument to
a string builtin, never compared, never scrutinised) is **elided** from the emitted artifact,
with a per-site warning naming what was dropped; the OpenFisca `period` parameter is the
canonical instance and is recognised as such. Any _inspected_ string use stays a hard
`LowerError` per §4.8. **Cost.** Emitted records are narrower than their L4 sources — a shape
divergence the emitted doc header must disclose (same disclosure slot as R10's). Equality-compared
strings are NOT rescued (a closed-world enum synthesis was considered and rejected: the string
domain is open). **Against.** Rejecting all strings is simpler and shape-preserving; but
measurement shows it would reject half the seed corpus and the BNA statute for fields that carry
no semantics, which fails this spec's "as much as possible survives" brief. **Not decided.**
Whether the elision list should be emitted machine-readably (a manifest) for round-trip tooling
that wants to reconstruct the full record shape.

**Addendum, 2026-08-16 (adversarial review): "never compared" now includes the comparisons nobody
writes down.** The condition above says the string must be "never an argument to a string builtin,
**never compared**, never scrutinised", and the implementation enforced that for an explicit field
_read_ only. A whole-record `EQUALS` reads every field implicitly and lowers to Catala `(a = b)`
over the **narrowed** structure, so the elided field drops out of the comparison: for
`P HAS name IS A STRING, age IS A NUMBER`, L4 answers `FALSE` on two records differing only in
`name` and the emitted Catala answered `true`. The same hole existed for `elem`/`contains` over a
`LIST OF P`, for `MAYBE P` equality, and for any record equality nested inside another record.

The check is now at the comparison site, not the projection. When a module emits any narrowed
structure, an `EQUALS` or `elem` must have at least one operand whose type is known and provably
free of a narrowed structure (transitively, through lists, options, record fields and enum
payloads); otherwise it is a `LowerError` naming the structures. When nothing was narrowed — every
module that does not use `STRING` at all — the check is skipped entirely and costs nothing. A
best-effort type is used deliberately: an operand whose type the lowering cannot determine is
treated as unsafe, which over-rejects rather than under-rejects.

**Addendum, 2026-09-21: elision carries upward — a structure can lose every field, and Catala has
no spelling for the result.** R11 narrows a structure. It does not follow that every narrowing
leaves something behind: a record all of whose fields are `STRING` loses all of them. The
implementation emitted what was left, and exited 0 doing it — `declaration structure P:` with no
fields, and the value `P { }`.

Both halves are refused by catala 1.2.1, and it reports them together from one `catala typecheck`:

```
│  Syntax error at "}":
│  » expected a list of field bindings of the form '-- fld : expression'.
├─➤ Empty.catala_en:20.52-53:
│ 20 │   definition r equals R { -- n: x -- sources: [P { }] -- ok: true }

│  No fields defined for structure P. Please define at least one.
├─➤ Empty.catala_en:6.23-24:
│  6 │ declaration structure P:
```

Measured 2026-09-21 on a hand-written probe, before any change to the emitter, so the question "is
there a spelling of an empty structure we should be using instead?" is answered rather than
assumed: there is not. That closes the option the fix would otherwise have preferred.

**Ruling.** A structure whose every field was elided is itself **elided**, and the elision
propagates. Concretely, and in the emitter today:

- the structure is not declared in the artifact, and a module-level note names it, in the same
  disclosure slot as the per-field notes — a reader told only "field `document` was elided" would
  not learn that `Provenance` is gone;
- a field of another structure whose type is _built from_ one (directly, or through a `LIST OF` or
  a `MAYBE`) is dropped too, with its own note, and its enclosing structure joins the `narrowed`
  set that §8.11's comparison guard reads. That can empty the enclosing structure in turn, so the
  computation is a fixpoint;
- naming such a structure in a type, reading such a field, or constructing one is a `LowerError`
  quoting the L4 name and both catala refusals.

Refusal rather than silence for the three reads, on §6's standing position: the fragment boundary
is a diagnostic. Elision rather than refusal for the declaration itself, because that is R11's
existing bargain — the citation apparatus a rule carries (which document, which clause) is exactly
what Catala cannot hold, and rejecting the whole module for it would fail this spec's "as much as
possible survives" brief. `jl4/examples/catala/all-string-record.l4` is the exhibit, and
`etc/validate-catala.mjs` runs the real toolchain over its golden.

**Not decided.** Whether the elided structure should still appear in the machine-readable manifest
the 2026-08-16 "Not decided" contemplates. It is a strictly larger loss than a dropped field and
has a stronger claim to be recorded there.

## 9. Non-goals (v1)

Reverse-direction transpilation (§5.2); deontic, temporal, effect/ledger layers (§5.1); money
inference (R2); string support (§4.8); French/Polish dialects (`.catala_en` only — dialect is a
pure lexer skin **[E]**, so this costs nothing semantically); external Text modules;
fold synthesis (R6); any change to L4 language semantics. (An earlier draft listed "Mode B
beyond its flag" here; R4's reversal makes Mode B the primary emission — see §8.4.)

## 10. Acceptance and sequencing

- **P1 — emit + typecheck.** `IR`/`Lower`/`Emit` + CLI; goldens for a seed corpus (the OpenFisca
  example trio ports under R11's period-elision: flat-tax, benefit, household); `catala
typecheck` green under R9 harness. Exit: every emitted golden typechecks. De-risked by review:
  the target syntax for the whole worked example is executed (Appendix A), and the toolchain
  exists (R9).
- **P2 — round-trip.** R7 test emission; `clerk test` green with L4-oracle expected blocks. Exit:
  agreement on the seed corpus's full `#EVAL` population.
- **P3 — literate weave.** R8 envelope on an inert-style statute (British Nationality Act or
  Housing Act grounds are the natural corpus candidates); `catala latex --wrap` renders. Exit: a
  woven PDF whose prose is the statute and whose code is the transpiled L4.
- **P4 — proof demo.** Mode B on one corpus with genuine provisos; Z3 discharges
  NoEmptyError/NoOverlappingExceptions. Exit: a machine-checked no-conflicting-provisos claim.
  De-risked by review: the plugin path runs (§4.11); what remains is the corpus.
  (R4's reversal pulls Mode B and its hardened equivalence gate into P1/P2 — emission and its
  equivalence scopes ship together, so P4 narrows to the real-proviso corpus demonstration.)

### 10.1 Corpus fragment-fit, measured 2026-08-16 **[E]**

Greps over the tree (worktrees at their noted branches), counting OUT-fragment constructs:

| corpus                      | lines     | STRING                       | deontic | recursion       | temporal | verdict                                             |
| --------------------------- | --------- | ---------------------------- | ------- | --------------- | -------- | --------------------------------------------------- |
| `bna.l4` (corpus/bna-smoke) | 998       | 1 (opaque)                   | 0       | 0               | 0        | ~100% under R11; 39 `YMD` uses map per R3           |
| OpenFisca trio + 7 more     | ~10 files | 5 files, all `period`/`name` | 0       | `scale.l4` only | 0        | ports under R11; `scale.l4` needs fold rewrite (R6) |
| `regcf.l4` (unstable)       | 1241      | 2                            | 14      | 0               | 17       | constitutive core ports; layers 2-3 OUT (§5.1)      |
| `regcf-wizard.l4`           | 779       | 54 (UI)                      | 0       | 0               | 1        | not a Catala target; §4.8 wizard note               |

The P3 literate-weave candidate is therefore **BNA**: near-total fragment fit, statute prose
already inline, and its `YMD` usage exercises R3's native-ops path rather than the emitted
helper. `scale.l4`'s structural recursion is the one seed-corpus casualty of R6 — its rewrite
target is `combine all … initially` over the bracket list, which is also the cleaner L4.

### 10.2 Authoring facts found while implementing P1 **[E]** (2026-08-16)

Two annotation-attachment behaviours found while implementing P1. Neither is a backend bug; both
change how a source file has to be written before `l4 catala` sees the export.

- **`@export` must sit above `GIVEN`.** In the slot between `GIVETH` and the head the annotation
  does not attach and `L4.Export.getExportedFunctions` does not report the decision at all.
  Appendix A originally wrote it there and did not round-trip as written; the listing was corrected
  on the base branch (`ea4b3f85`, 2026-08-18) to match `jl4/examples/catala/benefit.l4` and the
  unit fixture in `jl4-core/test/CatalaLowerSpec.hs`.
- **`@nonexhaustive` and `@export` must share one annotation, spelled `@export nonexhaustive`.**
  `parseDescText` consumes both keywords from a single description string
  (`jl4-core/src/L4/Export.hs`, `consumeKeywords`), but two separate `@…` lines occupy the same
  `annDesc` slot and the later one wins — so `@export` on its own line followed by `@nonexhaustive`
  loses the export, and the reverse order loses the partiality flag. §4.3's `impossible`-arm path is
  reachable only through the combined spelling.

### 10.3 What the R4 gate caught, first time out **[E]** (2026-08-16)

The hardened equivalence gate (§8.4) earned its keep on the day it shipped, on the second module
it was pointed at.

The arm-ladder builder rendered an n-arm `BRANCH` by making arm _i_ an exception to arm _i-1_. That
reads right in English and is backwards in Catala: `exception L` means "this rule wins over the rule
labelled `L`", so the chain has to run _upwards_ from the base — the last arm is an exception to the
base, and arm _i_ is an exception to arm _i+1_. On guards that are mutually exclusive nothing shows.
On a rate table whose guards nest — `income > 100000` implies `income > 50000` — the reversed ladder
silently returns the **widest** matching band: a filer on 200 000 was taxed at the 50 000 rate.

Nothing about the emitted file looked wrong; `catala typecheck` was green and every hand-read
example agreed. What reported it was `clerk test` on the module's own generated grid:
`all_agree = false`. That is the failure mode §8.4's "Against" paragraph names — _an unverified
semantic rewrite in a legal transpiler is the one bug class this project exists to prevent_ — and it
is the argument for the gate being **standing** rather than a development-time check: the reversal
would have survived any number of green typechecks.

The regression is pinned three ways: the ladder shape in `jl4-core/test/CatalaLowerSpec.hs`, the
emitted text in `jl4/tests-cli/Main.hs`, and the executed grid in
`jl4/examples/catala/expected/bands.catala_en`.

### 10.4 Emission facts found while implementing P2/P3 **[E]** (2026-08-16)

- **`catala test-scope` is a `clerk`-ism, not a `catala` subcommand.** `catala --help` lists no
  `test-scope`; what exists is `catala interpret --scope=S`. Inside a ` ```catala-test-cli ` block,
  though, `clerk test` rewrites `$ catala test-scope S -F json` into
  `catala interpret … --scope=S -F json` and runs it — so the spelling R7 prescribes is correct
  _in that position only_. Outside a block, use `clerk run FILE -s S -F json`, which also builds
  the stdlib the interpreter needs (a bare `catala interpret` fails with
  "Compiled OCaml object `Date_internal.cmxs` not found").
- **The emitted commands carry `--disable-warnings`, and must.** `clerk test` compares the whole of
  a command's output against the block. Interpreting one scope makes every _other_ scope in the
  module dead code, which the compiler warns about — so the warning text, and hence the expected
  block, depends on which scope is being run. Observed directly: the same grid block passed or
  failed depending on its position among the module's other test blocks.
- **JSON value shapes, read off Catala at `fdf4ccd5` (not the 1.2.1 release, which writes numbers as decimals; see the correction at the top).** `decimal` → an exact rational as a _string_
  (`"1000"`, `"5/2"`, `"1/3"`); `boolean` and `condition` → JSON booleans; `date` →
  `"YYYY-MM-DD"`; a payload-free constructor → its own name as a string; a constructor with a
  payload → a one-key object (`{"Blue":"3"}`); `optional of` → `"Absent"` / `{"Present":…}`; a
  structure → an object keyed by field name; a list → an array. This is what makes L4 the oracle
  cheap: L4's `Rational` renders into that form exactly, with no canonicalisation pass.
- **A line starting with `>` is a Catala directive, not Markdown.** Emitted prose that begins with a
  chevron — which quoted statute text may well do — fails the parse with "Unclosed block or missing
  newline at the end of file". `L4.Catala.Emit.proseLine` escapes it, and neutralises stray triple
  backticks the same way.
- **Fence order does not constrain declaration order.** A `scope` body may be emitted in a fence
  _before_ the scope it calls, and a toplevel `declaration … equals` may sit in a plain `catala`
  fence rather than the metadata one. Both checked; this is what lets R8 weave code fence by fence
  in the law's order rather than the dependency graph's.

### 10.5 What validation found **[E]** (2026-08-16)

The exhibit corpus went from three files to six: the OpenFisca `flat-tax` and `household` ports
P1's exit criterion names, plus `tariff.l4` for `CONSIDER`-on-enumeration and R10. Toolchain
result on the whole set: `catala typecheck` green ×6, `clerk test` **32/32**.

Two things worth recording.

- **The ports needed no edits.** `l4 catala jl4/examples/openfisca/flat-tax.l4` and the household
  file compile straight from the OpenFisca sources, unchanged — the same L4 file feeds both
  backends, and what makes it Catala-clean is R11's elision of the `period` plumbing string (and,
  in household, of `Person.name`) rather than any authoring change. That is the strongest available
  evidence for R11's "measurement shows rejecting all strings would reject half the seed corpus"
  argument: the half it would have rejected is exactly the half that turns out to need nothing.
  The copies under `jl4/examples/catala/` exist only so that directory is self-contained.

- **R10's disclosure was specified and not emitted.** §8.10's Cost paragraph says the
  `context`-versus-`input` divergence "is disclosed in the emitted doc header", and the weave's
  note block even cites `(R10, R11, §8.4)` — but nothing on the R10 path ever produced a note, so
  the only disclosures ever printed were R11's. Found by writing the first exhibit that actually
  carries a `TYPICALLY`. Fixed in `Lower.lowerExportDi` (`typicallyNotes`), pinned by a CLI test.
  The general shape is worth noting: a header that lists the rules it covers is not evidence that
  each of them fires.

## Appendix A — worked example **[E]** (executed 2026-08-16)

Both halves run: the L4 below evaluates to `1000` (`l4 run`, binary of 2026-08-04); the emitted
Catala typechecks and its test scope passes under `clerk test` against catala 1.2.1 built from
`d37aca74`, printing `result = 1,000.0` (same value; rendering divergence per R7's JSON
amendment). The `UNLESS` sits at a shallower indent than the `OR` — at equal indent L4's linter
correctly flags mixed AND/OR precedence (UNLESS desugars to `AND NOT`).

L4 source (v1 fragment):

```l4
DECLARE Applicant HAS
    age       IS A NUMBER
    income    IS A NUMBER
    isVeteran IS A BOOLEAN

@export
GIVEN a IS AN Applicant
GIVETH A BOOLEAN
DECIDE `eligible for benefit` IF
       a's age AT LEAST 65
    OR a's isVeteran
  UNLESS a's income GREATER THAN 100000

@export
GIVEN a IS AN Applicant
GIVETH A NUMBER
`benefit amount` a MEANS
    IF `eligible for benefit` a THEN 1000 PLUS bonus ELSE 0
    WHERE bonus MEANS IF a's isVeteran THEN 250 ELSE 0

#EVAL `benefit amount` (Applicant WITH age IS 70, income IS 50000, isVeteran IS FALSE)
```

Emitted `benefit.catala_en` (Mode A; law-text prose elided):

````markdown
> Module Benefit

```catala-metadata
declaration structure Applicant:
  data age content decimal
  data income content decimal
  data is_veteran content boolean

declaration scope EligibleForBenefit:
  input applicant content Applicant
  output eligible condition

declaration scope BenefitAmount:
  input applicant content Applicant
  output amount content decimal
```

```catala
declaration bonus content decimal depends on a content Applicant
  equals if a.is_veteran then 250.0 else 0.0

scope EligibleForBenefit:
  rule eligible under condition
    (applicant.age >= 65.0 or applicant.is_veteran)
    and not (applicant.income > 100000.0)
  consequence fulfilled

scope BenefitAmount:
  definition amount equals
    if (output of EligibleForBenefit with { -- applicant: applicant }).eligible
    then 1000.0 + bonus of applicant
    else 0.0

#[test] declaration scope Test1:
  output result content decimal

scope Test1:
  definition result equals
    (output of BenefitAmount with
       { -- applicant: Applicant { -- age: 70.0 -- income: 50000.0 -- is_veteran: false } }).amount
```

```catala-test-cli
$ catala test-scope Test1
┌─[RESULT]─ Test1 ─
│ result = 1,000.0
└─
```
````

(The block above is the human-format rendering as `clerk test --reset` records it, shown for
legibility; the production harness emits the `-F json` form per R7.)

Mode B rendering of the `UNLESS` proviso (R4, flag-gated), for comparison — this fragment also
typechecks, agrees with Mode A on a 7-point boundary grid, and passes `catala proof` (§4.4,
§4.11):

```catala
scope EligibleForBenefit:
  label base rule eligible under condition
    applicant.age >= 65.0 or applicant.is_veteran
  consequence fulfilled

  exception base rule eligible under condition
    applicant.income > 100000.0
  consequence not fulfilled
```

## Appendix B — the Mode A/B equivalence grid **[E]** (executed 2026-08-16)

The R4 gate's shape, run end to end: one module, both renderings, an `AgreeAt` comparison scope,
a boundary grid, and a Z3 pass. `catala typecheck` green; `clerk test` records the block shown;
`catala proof` reports "No errors found during the proof mode run" (§4.11's triviality caveat
applies). File `equivalence.catala_en`:

````markdown
> Module Equivalence

```catala-metadata
declaration structure Applicant:
  data age content decimal
  data income content decimal
  data is_veteran content boolean

declaration scope EligibleModeA:
  input applicant content Applicant
  output eligible condition

declaration scope EligibleModeB:
  input applicant content Applicant
  output eligible condition

declaration scope AgreeAt:
  input applicant content Applicant
  output agree content boolean

#[test] declaration scope TestGrid:
  output all_agree content boolean
```

```catala
scope EligibleModeA:
  rule eligible under condition
    (applicant.age >= 65.0 or applicant.is_veteran)
    and not (applicant.income > 100000.0)
  consequence fulfilled

scope EligibleModeB:
  label base rule eligible under condition
    applicant.age >= 65.0 or applicant.is_veteran
  consequence fulfilled

  exception base rule eligible under condition
    applicant.income > 100000.0
  consequence not fulfilled

scope AgreeAt:
  definition agree equals
    (output of EligibleModeA with { -- applicant: applicant }).eligible
    = (output of EligibleModeB with { -- applicant: applicant }).eligible

scope TestGrid:
  definition all_agree equals
    for all a among [
      Applicant { -- age: 70.0 -- income: 50000.0 -- is_veteran: false };
      Applicant { -- age: 70.0 -- income: 200000.0 -- is_veteran: false };
      Applicant { -- age: 30.0 -- income: 50000.0 -- is_veteran: true };
      Applicant { -- age: 30.0 -- income: 200000.0 -- is_veteran: true };
      Applicant { -- age: 30.0 -- income: 50000.0 -- is_veteran: false };
      Applicant { -- age: 64.0 -- income: 100000.0 -- is_veteran: false };
      Applicant { -- age: 65.0 -- income: 100000.0 -- is_veteran: false }
    ] we have (output of AgreeAt with { -- applicant: a }).agree
```

```catala-test-cli
$ catala test-scope TestGrid
┌─[RESULT]─ TestGrid ─
│ all_agree = true
└─
```
````
