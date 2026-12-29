# Open findings, 2026-09-05

> **Status: OPEN. None of these is fixed, and none has a branch as of 2026-09-05.** This file is
> not a spec and rules nothing. It is the durable home for defects and open questions that were
> found while a batch of design rulings was being recorded, and that would otherwise have existed
> only in a scratchpad and in one session's messages. Each entry carries a **witness** you can run
> and a **mechanism** you can read, so that acting on it needs no archaeology.
>
> **OF-13 onward were added later, from other work.** Each says where it came from and which tree it
> was measured on.
>
> **Scope.** Findings only. The rulings themselves are in their own documents:
> `IMPLICIT-PROPS-DESIGN.md` §11, `SUBJECT-TO-NOTWITHSTANDING-SPEC.md` §12,
> `SET-OPERATORS-SPEC.md` §18, `TEMPORAL-RULE-VERSION-DESIGN.md` §1.4.3.
>
> **Every finding has a stable id, `OF-n`, and the id is the handle — not its position in this
> file, and not a section number in some other spec.** Ids are never reused and never renumbered;
> new findings take the next free number. Cite `OF-3`, not "§3 of the findings file". This exists
> because three branches appended to `IMPLICIT-PROPS-DESIGN.md` §11 on one day and collided, which
> is what a positional handle does under concurrency.
>
> **Rulings-bench cards are cited by SLUG, never as a bare "D8".** The 2026-09-05 bench is
> `D1-dmn-refuse-image`, `D2-subject-to-syntax`, `D3-temporal-934`, `D4-not-precedence`,
> `D5-computed-fields-purity`, `D6-precommencement-gate`, `D7-small-language-cluster`,
> **`D8-imports-namespacing`**, `D9-release-and-partition`, `D10-corpus-selection`. A bare `D8` is
> already ambiguous in this repo: `DATE-LIBRARY-SPEC.md` has **R-D8** (no algebraic rewrites over
> date expressions) and `yc-safe/SPEC-NOTES.md` has its own **D8** (two-round collusion against the
> SAFE holder). Cite the slug.
>
> **Who found what is deliberately not recorded.** What is recorded is what was measured, when,
> and on which binary — because that is what a later reader has to re-check.

## Cautions for anyone re-checking these

**Line numbers here are `origin/unstable` at `b2a3faac`, and they drift between branches.** Three
different line numbers were in circulation for one function on one day: `mergeResultTypeInto` is at
`TypeCheck.hs:4847` on `b2a3faac`, at `:4891` on `props/tdnr-collapse`, and was cited as `:4958`
from a third tree. **Always name the tree with the line.** Twice on 2026-09-05 a borrowed
`file:line` would have caused a wrong action, and once (**OF-6**) the citation was right while the
verification had been taken against the wrong branch — so "which branch" belongs in the same reflex
as "which line".

**Three branches appended to `IMPLICIT-PROPS-DESIGN.md` §11 on one day, and two of them collided.
Resolved 2026-09-05 — recorded because the resolution is the reason the numbers are what they are.**
`props/tdnr-collapse` took **§11.15** and reached `unstable` in **#338**, leaving a deliberate gap
at §11.14. `props/assume-sweep` filled that gap with its own **§11.14** (sequencing item 6) and
reached `unstable` in **#337**. `props/rulings` had also written **§11.14, §11.15 and §11.16**, and had to
renumber **twice**: once when #338 made two of its three headings duplicates, and again when #344
(discharge) took **§11.16** on `unstable`. It now holds **§11.17 (R13), §11.18 (R14), §11.19** (the
cross-`IMPORT` ruling), re-derived against the real head each time rather than a predicted one.
**Twice is the finding**, not the numbers: an append-only numbered list in a file several branches
edit will keep colliding for as long as the numbers are the handle. **The lesson, not the numbers:**
a positional handle is not safe under concurrent authorship, so prefer the stable ruling id
(`R13`, `R14`) where one exists, and — as this file does — give defect records ids of their own
rather than section numbers.

**A retracted cause is not finished until whatever rested on it has been re-derived.** _A wrong
cause does not stay in the sentence that states it — it propagates into whatever was built to check
the claim, and a test written against a misdiagnosed symptom is worse than none, because it reports
green._ The instance that produced this is in **OF-1**: a mechanism claim was retracted, and the
retraction exposed that the fix's own acceptance marker had been written against the misdiagnosed
symptom. When you retract a cause, grep for what cites it — tests first.

**A grep is only a detector when the term has no legitimate uses.** Measured on `doc/` 2026-09-05:
a wide banned-word sweep returns 590 hits across 90 files (`parameters` 95, `evaluation` 72,
`argument` 66, `parameter` 65) and almost all are correct — `robdd.md` says "variable" twelve times
because a variable in a reduced ordered binary decision diagram is called a variable — so the real
defects are indistinguishable from the noise. A narrow grep for a **retired** term is a different
instrument: `binder` returns 23 hits, all classifiable in seconds, because a word we coined and then
retired has no legitimate uses. **Scope a term sweep to retired vocabulary.** And note the trap one
level up: a hit count is a property of the **branch**, not of the tree — `grep -rn 'roposed, not
landed' doc/` is 0 on one branch and 30 on another.

**`grep -c` over an `.l4` file counts comments.** `regcf-denovo.l4` matches its floor binding eight
times outside the declaration and has seven arms; the eighth, at `:3035`, is inside prose. Drop
lines whose first non-space characters are `--`.

---

## OF-1 — declaration-order sensitivity in TDNR candidate resolution. RECORDED ELSEWHERE

**Do not re-record this here.** It is written up in full, with its four-line witness and its
mechanism, in `IMPLICIT-PROPS-DESIGN.md` §11.15, which reached `unstable` in #338 ("Correction to the
finding this discharges"). In one line: a bare `ASSUME f IS A FUNCTION FROM … TO …` reaches the
scan phase with no result type, because `scanFunSigAssume`'s `mergeResultTypeInto` returns an
empty-`GIVEN`/no-`GIVETH` signature unchanged and drops the type, so a use checked before
`inferAssume` reaches it sees a candidate that unifies with anything.

Three properties of it are worth repeating **because they change how you test it**: it is order
_sensitive_ (the `#EVAL` above the two `ASSUME`s gives one `AmbiguousTermError`, below them gives
zero); the same overload written as two `DECIDE`s, or as `ASSUME`s in `GIVEN`/`GIVETH` form, is
order-**in**sensitive; and it **predates section binders**, so it is not a props defect and will not
be fixed by anything in that programme.

**Entered here only so that a reader of this file is not told seven findings and given six.**

**And one thing worth keeping beyond the finding itself: the wrong cause had reached a test.**
`IMPLICIT-PROPS-DESIGN.md` §11.14 (written on `props/assume-sweep`, on `unstable` since #337)
originally offered `macma3.l4` as a second instance of the
section-binder collapse — the two "multiple definitions" diagnostics vanish on migration, which is
true — and attributed the vanishing to that collapse, which is not. `gm-assume-sweep` retracted it
visibly in `9af84932` ("the effect was real, the cause was not") rather than quietly editing it out,
and the retraction is what exposed the real damage: **the acceptance test for the fix rested on the
misattributed symptom.** Its marker had read "`macma3.l4`'s two suppressed 'multiple definitions'
errors must come back"; a fix could have satisfied that for the wrong reason, or failed it while
being correct. The repaired marker reads "the printed module must keep every binding rather than
only the first", and says in terms that `macma3.l4` is **not** part of the acceptance test.

The general shape, which is why it is recorded here and not only in that branch's history: **a
wrong cause does not stay in the sentence that states it.** It propagates into whatever was built to
check the claim, and a test written against a misdiagnosed symptom is worse than no test, because it
reports green. When a mechanism claim is retracted, the retraction is not finished until whatever
was built on it has been re-derived.

## OF-2 — `isSectionBinderElaboration` keys on the raw name. RECORDED ELSEWHERE

**Do not re-record this here either.** Same section, same branch (`props/tdnr-collapse`,
`IMPLICIT-PROPS-DESIGN.md` §11.15 (on `unstable` since #338), "Not fixed here, same family"), where it is written up with the
repair options. In one line: `L4.Names.isSectionBinderElaboration` (`jl4-core/src/L4/Names.hs:48-51`
on `b2a3faac`) tests ``rawName (getName n) `elem` ns``, and the docstring's ground for that —
"a section that also spells out an `ASSUME`of a name its own`GIVEN` binds is already a duplicate
definition, so the name-based test has no reachable false positive" (`Names.hs:45-47`) — **is false
under type-directed name resolution**, where two same-named `ASSUME`s at different types are not a
duplicate definition.

**What this file adds: where it bites and how loudly.** Evaluation is unaffected — the elaborations
stay distinct and they are what evaluates. The damage is at the printer and therefore at everything
that re-emits a module through it: `prettyLayout` drops the hand-written `ASSUME` as though it were
the binder's elaboration, so the printed module fails to type-check. `l4 batch` re-emits through
`prettyLayout`, so it **fails loudly rather than answering wrongly**. Three call sites share the
helper: `Print.hs:588`, `Names.hs:77`, `Export.hs:455`.

**This blocks `PROPS-REDTEAM-2026-09-03.md` §6 item 7 (migration and deprecation).** It is exactly
the shape the corpus sweep produces wherever a section acquires a binder while keeping an overloaded
`ASSUME` of the same name.

**The "zero instances today" bound HAS EXPIRED. Restated from the current tree.** It was written
against `b2a3faac`, where 7 `.l4` files carried a section binder (13 sites). Re-measured on
`origin/unstable` **`063ddd34`** (after #337 and #344): **93 files / 140 sites** of 854 `.l4` files,
counting a `GIVEN` indented past a `§` on the line after the heading. That is a thirteen-fold
growth in the population this defect needs, in one evening. What has **not** been re-measured is
how many of the 93 pair a section binder with a hand-written overloaded `ASSUME` of the same name,
which is the actual trigger — so the honest statement is that the _bound_ is gone and the _count_
is unknown, not that the count is still zero. **Do not quote "zero instances"; it was a property of
a tree that no longer exists.**

---

## OF-3 — `l4 batch`'s generated wrapper lands inside whatever section is open at end of file

**Severity: loud failure, not a wrong answer. No owner. Owed upstream as an issue.**

**Mechanism.** `jl4/app/L4/Cli/Batch.hs:341-342` builds the program it evaluates by plain text
concatenation:

```haskell
      let wrapperCode     = generateBatchWrapper exportFn.exportName givenParams assumeParams input
          combinedProgram = filteredSource <> wrapperCode
```

`generateBatchWrapper` emits at column 1, and `filteredSource` is `prettyLayout filteredModule`,
which does not close the module's sections. So the wrapper's definitions are parsed as members of
whichever `§` is still open at the end of the file, and they are **qualified by it**. Where the
export reads a binder belonging to a _different_ section, the wrapper defines the name in the wrong
place and the run fails.

**Witness** (`l4-base2`, `unstable` + #333 + #334; reproduced 2026-09-05):

```l4
IMPORT prelude

§ `A`
    GIVEN n IS A NUMBER

@export
GIVETH A NUMBER
`from A` MEANS n

§ `B`
    GIVEN n IS A NUMBER

GIVETH A NUMBER
`from B` MEANS n
```

```
$ l4 batch wrapperscope.l4 -e 'from A' -i '{"n":7}'
… "status":"error" …
  There are multiple definitions for the identifier n …
    B.n (defined at wrapperscope.l4.batch1.l4:26:1-2) of type NUMBER
    B.n (defined at wrapperscope.l4.batch1.l4:8:11-12) of type NUMBER
```

`26:1-2` is the wrapper, at **column 1**, and the diagnostic qualifies it **`B.`** — it landed
inside `§ B`. **Control**, the same file with `§ B` deleted so that `§ A` is the open section:
`{"result":7,"status":"success"}`.

**What would close it.** The wrapper has to be emitted at module scope regardless of the source's
section structure — either by closing the sections in `filteredSource`, or by emitting the wrapper
before rather than after it, or by having `prettyLayout` render an explicit end. Any of the three
needs a fixture in `jl4/tests-cli` of the shape above.

**Reachability: LIVE TODAY, not latent — corrected 2026-09-05 after this entry was first written.**
The original text here said "low … section binders exist in seven files, all fixtures". One of those
seven is **`doc/reference/syntax/section-given-example.l4`, a shipped documentation example linked
from a doc page**, and it is already broken:

```
$ l4 batch doc/reference/syntax/section-given-example.l4 -i '{"amount":100,"applicable rate":0.1,"surcharge":2}'
… "status":"error", "output":null …
  There are multiple definitions for the identifier `applicable rate` …
    `Ordinary signatures`.`applicable rate` (defined at …batch1.l4:37:1-18) of type NUMBER
    Rates.`Concessionary rates`.`applicable rate` (defined at …batch1.l4:11:11-28) of type NUMBER
```

The file's last section is `§ Ordinary signatures`, and that is what the wrapper's redefinition at
line 37 is qualified by. **Nothing catches this**: `doc/test-docs.sh` runs `l4 check` on the file,
which succeeds, and never runs `l4 batch`.

**And the population grows by an order of magnitude very soon.** Measured 2026-09-05 by counting a
`GIVEN` indented past a `§` on the line after the heading: `b2a3faac` has **7 files / 13 sites**;
`props/assume-sweep` has **76 files / 110 sites**. Every file the sweep gives a section binder to,
and whose last section is not the one its export reads from, joins this.

---

## OF-4 — BPMN: what an exclusive gateway does with a `null` from a `businessRuleTask`. UNMEASURED

**Status: an open question, not a finding. Nothing here is measured, and it is written down as
unmeasured deliberately rather than guessed at.**

**Why it matters now.** `IMPLICIT-PROPS-DESIGN.md` §11.9.1 rules that a reachable `REFUSE` lowers to
FEEL `null` in DMN. BPMN wires to DMN through `businessRuleTask`, so a refusing decision can now
hand a `null` to a gateway that has to branch on it. Nobody has run that.

**The question, in three parts.** When a `businessRuleTask` returns `null` and an `exclusiveGateway`
downstream branches on that result, does the process (a) take the default flow, (b) take no flow and
stall, or (c) raise? **And do the two engines agree?** A silent divergence here is the same class of
defect as the measured `null`-against-`<outputValues>` divergence between KIE and Camunda.

**The rig already exists, so this is a measurement, not a project.** `jl4/examples/bpmn/expected/`
holds the artifacts; `regcf-advertising.bpmn` and `regcf-reporting.bpmn` each carry both a
`businessRuleTask` and two `exclusiveGateway`s, which is the combination in question;
`etc/bpmn-kie-baseline.txt` is the jBPM/KIE baseline and says at its head that it is "measured, not
intended". The experiment is to drive one of those two through a case whose decision refuses, on
both engines, and record what each does.

**Until it is measured, no document should assert what BPMN does with a refusal.**

---

## OF-5 — a `WHERE` local silently shadows a section `GIVEN` of the same name

**Severity: silent wrong answer. No defect owner; a documentation owner exists.**

**Mechanism.** R3 (`IMPLICIT-PROPS-DESIGN.md` §11.4) enforces one binder per name per root, and R5
(§11.7) ranks `WHERE`/`LET` locals innermost, above section `GIVEN`s. Those two are consistent, but
the check that would report the collision never fires: the local is a 0-ary definition with no
`GIVEN` of its own, so the one-name-per-root check does not see it as a binder at all. The shadow is
therefore legal, intended by the ranking, and **completely unannounced**.

**Witness** (`l4-base2`; reproduced 2026-09-05):

```l4
§ `Rates`
    GIVEN n IS A NUMBER

@export
GIVETH A NUMBER
`reads the binder` MEANS n

@export
GIVETH A NUMBER
`shadows the binder` MEANS n
    WHERE
        n MEANS 51
```

With `n` supplied as **4**, in one evaluation:

| entrypoint           | result |
| -------------------- | ------ |
| `reads the binder`   | **4**  |
| `shadows the binder` | **51** |

`l4 check` reports `Check succeeded`; `l4 run` emits **zero** diagnostics at `Warning` or above;
both `l4 batch` rows report `"status":"success"`. The caller supplied a value, the model ignored it,
and nothing said so.

**What would close it.** A warning at the point a `WHERE`/`LET` local shadows a visible section
binder — not an error, because the ranking is deliberate and R5 rules it. The honest minimum is that
supplying a value which is then shadowed should not be silent, since that is a caller-visible lie.

**Related, and not the same.** This is distinct from `LET` shadowing a name in scope, which is
already an error (R9, §11.13) _(over another name of the same rule; over a section `GIVEN` a `LET` is accepted as silently as a `WHERE`)_. The gap is specifically the 0-ary `WHERE` local.

---

## OF-6 — smucclaw/l4-ide#948 is fixed on `unstable` and live on `main`

**Status: a disagreement about state, recorded with the measurement rather than resolved by
assertion. Nothing has been posted to the issue.**

A design card asserted the issue was fixed and cited `MixfixRegistry.hs:70`. A later review reported
it still live, citing `Parser/MixfixRegistry.hs:56-64`, on the ground that `gatherTop`'s catch-all
`_ -> mempty` swallows a `Section`, so `prelude.l4` — which wraps its whole body in `§ Prelude` —
registers zero mixfix hints. **Both are partly right, and the difference is the branch.**

**Measured 2026-09-05.** On `b2a3faac` (`origin/unstable`), `jl4-core/src/L4/Parser/MixfixRegistry.hs`
carries, at `:70`, ahead of the catch-all at `:71`:

```haskell
      Section _ (MkSection _ _ _ _ decls) -> foldMap gatherTop decls
```

with a comment at `:64-69` naming the `§ Prelude` case verbatim. It arrived in `355ea081`
(2026-09-04 22:51 +0800), which is on the ancestry path through `1b49b57c`, "Merge pull request
#333". **On `origin/main` the catch-all is at line 64 with no `Section` case** — which is exactly
the window the later review quoted. So the card's line number was right; its directory
(`Parser/`, not `Mixfix/`) was wrong; and its conclusion is right for `unstable` and wrong for
`main`.

**Witness — the bug reproduces on demand across the fix boundary.** The mechanism reported by the
review is correct: an empty registry skips the keyword gate and accepts identifier chains
permissively, so the defect only bites a module that declares an operator of its own AND uses one
from the prelude. No corpus file has that combination. This one does:

```l4
IMPORT prelude

GIVEN a IS A NUMBER
      b IS A NUMBER
GIVETH A NUMBER
a `plussed with` b MEANS a PLUS b

`s` MEANS SET OF 1, 2, 3
`t` MEANS 2 `is in` `s`

#EVAL 1 `plussed with` 2
#EVAL `t`
```

| binary                               | file                                 | result                                                      |
| ------------------------------------ | ------------------------------------ | ----------------------------------------------------------- |
| post-#333 (`unstable` + #333 + #334) | as above                             | `3`, `TRUE`, **0 errors**                                   |
| 2026-08-27 build (pre-#333)          | as above                             | parser **error**, ``unexpected `is in` ``, at `13:13-13:20` |
| 2026-08-27 build (pre-#333)          | as above, **local operator deleted** | 0 errors                                                    |

The third row is the control: with the registry empty the gate is off and the same prelude operator
parses, which is why this survived so long.

**The honest statement of state is neither "fixed" nor "open":** the root cause is repaired on
`unstable` by #333 and is still present on `main`, so the issue closes when `unstable` reaches
`main`. **Do not close it on the strength of a `main` checkout, and do not keep it open on the
strength of an `unstable` one.**

**Consequence for the implicit-prelude work.** An implicit prelude gives every file the
`IMPORT prelude` this defect needs. On `unstable` the hints now cross the `§ Prelude` wrapper and
the probe above passes, so #948 is a neighbour. On `main` it is a hard prerequisite. Which one
applies depends on the base that work is cut from.

---

## OF-7 — the read-set does not cross an `IMPORT`, and neither does the supply path

**Severity: a false green, then a loud failure. The ORDERING is ruled in
`IMPLICIT-PROPS-DESIGN.md` §11.19 — the refusal first, the closure second — and this is the record
that ruling points at.** Also listed in `PROPS-REDTEAM-2026-09-03.md` §7.

> **STATUS 2026-09-08: the REFUSAL is BUILT; the closure is not, and remains the ruled end state
> (R-X3).** `Export.validateExportImplicitImports` refuses an `@export` whose closure reaches a
> definition in an imported module with a non-empty read-set, as a new check error
> `ImplicitCrossesImport`. The one fact that had to cross the boundary to make that possible is a
> `Set Unique` of readers (`CheckResult.implicitReaders` → `CheckEnv.importedImplicitReaders`); no
> dependency AST is needed, because a refusal needs to know _that_ a callee has implicits, never
> _which_. Fixture `not-ok/import/export-refused.l4`. Full record, including the one corpus file it
> refused and why that file's encoding was wrong: `IMPLICIT-PROPS-DESIGN.md` §11.19 and §11.22.
>
> **Two corrections to the text below, made where it is wrong rather than appended:** the `Export.hs`
> line numbers had moved (they are re-cited against `6e9b57bb` below), and `regcf-wizard.l4` carries
> **six** `@export`s, not eight.

**The hole, measured 2026-09-05** (probe `scratchpad/consult/adv-d5/cf5.l4` + `lib_c.l4`, run on
`l4-base2`). `lib_c.l4` declares a section `GIVEN rate3 IS A NUMBER TYPICALLY 0.05` and a helper
`scaled3` that reads it. `cf5.l4` imports `lib_c` and exports `top5 m MEANS scaled3 m`. Then:

| command                                        | result                                                                                                                       |
| ---------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `l4 batch cf5.l4 -i in5.json --validate-only`  | `{"errors":[],"input":{"m":100,"rate3":0.99},"status":"valid"}` — **a false green**                                          |
| `l4 batch cf5.l4 -i in5.json`                  | `status: error`, "I could not continue evaluating, because I needed to know the value of `rate3` but it is an assumed term." |
| the same with `rate3` **omitted** from the row | byte-identical error                                                                                                         |

So `rate3` is neither demanded nor delivered: `--validate-only` passes an input that cannot
evaluate, and a value supplied under that name is **accepted into the row and ignored**.

**Both halves must be named, or the next person fixes the half that makes it worse.**

1. **The read-set collector does not follow `IMPORT`.** Its three sites are per-module by type
   signature: `assumesFromModule :: Module Resolved -> …` (`Export.hs:302` @ `6e9b57bb`),
   `decideBodiesFromModule :: Module Resolved -> …` (`Export.hs:380` @ `6e9b57bb`, the call graph's
   edge table), and `rewriteModuleAssumes :: … -> Module Resolved -> Module Resolved`
   (`Export.hs:451` @ `6e9b57bb`). The
   card's prior analysis said the fix is "confined to one module: `Export.hs` is the only place the
   closure is computed"; it is one of four sites, and the fourth is not in `Export.hs` at all.
   (Line numbers re-measured 2026-09-08; the three cited here were `:300`, `:377` and `:441`, all
   drifted. This is why a bare `Foo.hs:1234` is worth nothing without its ref.)
2. **The supply path cannot deliver across an `IMPORT` even if the collector did.** `l4 batch`
   supplies a read binder by **rewriting the module's source**: it drops the binder's declaration
   and redefines it over the decoded row in a generated wrapper (`jl4/app/L4/Cli/Batch.hs:221-236`,
   which explains why a `LET` would not do), then concatenates
   `filteredSource <> wrapperCode` (`Batch.hs:340-342`). `filteredSource` is
   `prettyLayout filteredModule`, and `prettyLayout` **re-emits the `IMPORT`** verbatim
   (`jl4-core/src/L4/Print.hs:561-563`), so the imported module is re-resolved from disk and the
   rewrite never reaches it.

**Therefore the refusal comes first.** Closing the collector over imports, on its own, converts a
false green into a **demanded-then-silently-ignored** parameter — the schema would require `rate3`,
`--validate-only` would enforce it, and `Batch.hs` would still be unable to put the value where the
callee reads it. `l4 check`/`l4 batch` must **refuse** an export whose read-set crosses an `IMPORT`
before the closure is allowed to find one.

**Exposure today: zero corpus files.** Measured 2026-09-05 over the **25 distinct module names
appearing in an `IMPORT` line** across `jl4 jl4-core doc`: **three** of them contain an `ASSUME` at
all — `jl4-core/libraries/daydate.l4:104`, `jl4/examples/legal/regcf/regcf.l4:143` and `:486`, and
`jl4/experiments/thailand-cosmetics/prelude.l4:665` (`ASSUME TBD`, a vendored copy of the stdlib's)
— and **all four lines are refusal-role**, so none of them is in the discharge population. (The
card said "every one at `ASSUME` = 0 except regcf's two"; it missed `daydate` and the vendored
prelude. Its conclusion is unchanged and slightly strengthened: **zero term-role `ASSUME`s live in
an imported module today.**) ~~Section `GIVEN` exists in only 7 files on `b2a3faac`, all fixtures added by PR #333, and none of
them is imported.~~ **THAT BOUND HAS EXPIRED, and the exposure is no longer zero.** Re-measured on
`origin/unstable` **`063ddd34`**: **93 files carry a section binder** (140 sites), and **one of them
is imported** — `jl4/examples/legal/regcf/regcf.l4`, which acquired a section `GIVEN` at `:468` in
the sweep and is imported by `jl4/examples/legal/regcf/regcf-wizard.l4`, a file carrying ~~eight~~
**six** `@export`s (`grep -c '^@export'`, re-counted 2026-09-08). **Of those six, exactly one —
`raise check` — was refused when the check was built, which is this defect's own probe.** The sweep's
conversion of that binder is now understood to have been a mis-classification of a refusal-role
`ASSUME`, and is reverted; see `IMPLICIT-PROPS-DESIGN.md` §11.22.

**This is NOT new, and the crash half is already fixed. Corrected before it was written up as a
find.** `IMPLICIT-PROPS-DESIGN.md` §11.16 ("Crossing an `IMPORT` was reachable and crashed; it is
now handled in the evaluator") reached the same pair on the sweep tree `a1525a89`, measured six
sites dying with `Internal error: given signatures' values' lengths do not match`, and repaired it
in `L4.EvaluateLazy.Machine.matchGivens'`. `ok/section-given-import-def.l4` and
`ok/section-given-import-call.l4` pin the fix.

**What §11.16 explicitly leaves open is the half OF-7 is about**, and it says so: "the importer
still cannot `WITH`-supply that binder: `CheckEnv.sectionBinderNames` is per module, so the name is
not suppliable across the boundary and the imported module's own `TYPICALLY` (or 'assumed term')
applies." §11.16 characterises what remains as **loud, not silent**.

**MEASURED 2026-09-05 on `063ddd34`, with that tree's own binary. It bites, and it is LOUD.**
`regcf-wizard.l4`'s `raise check` calls `financial statements required` (`regcf-wizard.l4:345`),
whose first arm reads the imported binder when the rule date is inside the COVID window
**and** the aggregate is in the band (`regcf.l4:510-513`: above tier 1, at most 250,000). Driving
exactly that — a valid `plan` row, aggregate 200,000, `--fixed-now 2021-06-01T00:00:00Z`:

| command                      | result                                                                                                           |
| ---------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `l4 batch … --validate-only` | `{"status":"valid","errors":[]}` — **a false green, exactly OF-7's shape**                                       |
| the same row, actually run   | `{"status":"error"}` — "The value `the COVID-19 temporary rules…` reached a CONSIDER that has no branch for it." |

**Classification: loud, not silent.** No wrong answer is produced and the failure is
unmissable, so `IMPLICIT-PROPS-DESIGN.md` §11.16's "what remains is loud, not silent" **holds** on
the corpus's own witness. What OF-7 contributes is that `--validate-only` is still the false green
in front of it — the schema demands only the export's own record parameter (`plan`), never the
imported binder, so validation passes a row that provably cannot evaluate.

**One correction to §11.16's predicted mechanism, which does not change its conclusion.** §11.16
expects "the imported module's own `TYPICALLY` (or 'assumed term') applies". Neither happens: that
binder carries no `TYPICALLY`, and the observable is not "is an assumed term" but a **`CONSIDER`
exhaustiveness failure** — the binder's value flows into `why those financial statements for`'s
three-arm `CONSIDER` and matches none of them. Same severity, different message; worth knowing for
anyone grepping logs for "assumed term" to find this class.

**Other exports:** `can this company raise` behaves identically (same `plan` parameter, same path);
`investment limit check`, `resale check` and `reporting exit check` take different records and are
correctly rejected by `--validate-only` for the wrong row, which is not this defect. (`gm-discharge` measured the same independently and recorded the same
deferral.) **After discharge the exposed population is
every file that imports a migrated domain module** — 664 `ASSUME` lines in 105 files become section
binders in exactly the modules other files import, which is R0's committed cost arriving.

**One sequencing disagreement with the card's prior analysis, resolved in favour of the earlier
fix.** It proposed updating `doc/reference/syntax/section-given.md:164` "in the same PR as the fix,
not before". That line said the crossing behaviour is "not asserted"; it is now measured. Leaving a
known false green documented as unknown for the length of a queue is the drift the user-level
`CLAUDE.md` rule 1 forbids, so the page is corrected in this change and says what happens today.

---

## OF-8 — the KIE/Camunda DMN harness compiles with `--release 11`

**Severity: toolchain. A fix is identified and deliberately NOT applied.**

`etc/kie-dmn-check/run.sh:84` compiles the harness's Java source with
`javac -nowarn --release 11`. Raising it to `--release 21` is the identified fix and was **held
back on purpose**: it changes what every CI run compiles, so it is not a change to make inside an
unrelated PR.

**Recorded so the decision is not re-litigated from scratch.** The next person to hit this should
know that the number is deliberate, that the reason is blast radius rather than compatibility, and
that the change wants its own PR with the DMN engine jobs run green on it.

---

## OF-9 — R3 root-form placement dependence — REPORTED, NOT REPRODUCED HERE

**Severity: unknown until reproduced. Recorded on report, and labelled as such.**

Reported 2026-09-05: a directive of the form `#EVAL f WITH foo IS 4` answers **40** when placed
under `§§ 1` and stops with **"… is an assumed term"** when placed under `§§ 2`, in a module whose
subtraction rule is absent. If that holds, it is a placement dependence in how a root's requirement
is resolved under R3 — the same _shape_ as OF-1 (an answer that depends on where a line sits) but a
different mechanism, since R3 is about section visibility rather than about scan-time candidate
types.

**This entry carries no witness file and was not re-measured for this record**, unlike OF-3, OF-5,
OF-6 and OF-7. Treat it as a lead to reproduce, not as a measured finding — and when it is
reproduced, replace this paragraph with the file and the two outputs.

---

## OF-10 — `jl4-lsp`'s out-of-scope quick fix inserts an `ASSUME`, which R0 deprecates

**Severity: low. Already scheduled, recorded so it is not forgotten between now and then.**

**DISCHARGED.** The term role was repointed on 2026-09-06 (`e7531ba72`): an out-of-scope term now gets a section `GIVEN`, or the enclosing rule's `GIVEN`.
The type role followed on 2026-10-07 (branch `fix/lsp-unknown-type-declare`): an out-of-scope type now gets a bodiless `DECLARE T`, per `IMPLICIT-PROPS-DESIGN.md` §11.1.1.
Neither offers an `ASSUME`, and the handler is now `outOfScopeDeclarationQuickFix`; see `IMPLICIT-PROPS-DESIGN.md` §11.1.3.
The text below is the finding as recorded on 2026-09-05; its line numbers are no longer current.

`outOfScopeAssumeQuickFix` (`jl4-lsp/app/LSP/L4/Handlers.hs:1010`, offered at `:336`) resolves an
out-of-scope name by offering to insert an `ASSUME`. R0 (`IMPLICIT-PROPS-DESIGN.md` §11.1)
deprecates `ASSUME`, so the editor's own quick fix will be generating the deprecated spelling for as
long as it stands.

**Ruled to land with `PROPS-REDTEAM-2026-09-03.md` §6 item 5 (discharge), not before** — the quick
fix cannot offer a section `GIVEN` until the section-binder path is the one the compiler discharges.
Entered here only because "scheduled" and "remembered" are different states.

---

## OF-11 — two backend diagnostics call a section `GIVEN` a "binder", which the docs have retired

**Severity: cosmetic, but the coupling is the point. Unowned.**

`jl4-core/src/L4/Relational/Lower.hs:398` emits "… is a local helper that needs an enclosing
**binder**", and `jl4-core/src/L4/Blawx/Lower.hs:1143` emits "argument has no L4 **binder** (a
record field, or a `GIVETH` …)". Both describe our own construct, and "binder" is the term the
documentation panel retired in favour of naming the construct — a section `GIVEN`, a rule `GIVEN`,
a fact.

**The sequencing rule, which is the transferable part:** docs first, message second, and **whoever
changes the message owns every page that quotes it.** A page quoting a diagnostic is coupled to the
compiler's wording, so re-wording without grepping the pages breaks them silently — they still
render, they are just no longer true.

**What would close it.** Re-word both messages, then re-grep `doc/` for the old strings. Neither
message has a golden, so nothing will tell you if you miss a page.

---

## OF-12 — nothing compares a quoted screen in `doc/` against what the binary actually prints

**Severity: a whole class of doc defect with no detector. Unowned and uncosted.**

`doc/test-docs.sh` has exactly two parts — PART 1 checks markdown links, PART 2 type-checks the
`.l4` files — and **structurally cannot** do this: it never compares a fenced block to real output.
A page that quotes a diagnostic, a `--help` screen or an evaluation result is checked for nothing.
It renders, it links, its `.l4` companion type-checks, and its quoted screen can say whatever it
said the day it was pasted.

**Sketch, not a design:** extract fenced blocks that look like tool output, re-run the command that
produced them, diff. The hard parts are recognising which fences are output rather than source, and
normalising what legitimately varies — paths, timings, line numbers.

**Why it is worth costing.** It is the only mechanical answer to the defect class a grep cannot
find: a page whose prose is a _false technical claim_ reads identically to a page whose prose is
true (`NOT` precedence was tonight's instance), and a quoted screen is the one place where truth is
machine-checkable. It would also catch OF-11's re-wording before it reached a page.

---

## OF-13 — jl4-service cuts a list answer longer than 200 elements short, with `null`s and a 200

**Severity: a silent wrong answer. Filed as smucclaw/l4-ide#1005; unowned.**

**Status 2026-12-28: fixed by the change that closes legalese/l4-ide#1485.** A list is read cell by cell, each to a limit of its own (100,000 cells for a caller that hands the answer on, 201 for one that prints it), and no cell takes a level, and a caller that hands the answer on fails with the limit's name where it gave `null`. The text below is the finding as made on 2026-10-06.

Found while fixing smucclaw/l4-ide#1003 (legalese/l4-ide#562), and measured 2026-10-06 on that branch, `eba40d689`.
A list answer of more than 200 elements on the direct path, or more than 199 on the wrapper path, comes back cut short and ending in two `null`s, with status 200.
`l4 run` cuts the same list in the same place but prints `...`.

**Witness:** `DECIDE many IS range 1 n` with `IMPORT prelude`, called with `{"n":201,"pad":1}`, returns 202 elements ending `200, null, null`.
The issue has the six-row table.

**Mechanism:** normal-form evaluation stops at depth 200 (`maximumStackSize`, `jl4-core/src/L4/EvaluateLazy/Exceptions.hs:152`) and returns `Omitted` below it; each list cell is one level deeper; the service encodes `Omitted` as `null`.
The wrapper's `JUST` uses one level, hence 199.

---

## OF-14 — on jl4-service's wrapper path, a `LIST OF NUMBER` input fails with a type error

**Severity: a request that cannot be served, loudly. Filed as smucclaw/l4-ide#1006; unowned.**

Found and measured as OF-13 was.
`{"xs":[1,2,3],"pad":1}` to `GIVEN xs IS A LIST OF NUMBER` answers `200 6`; `{"xs":[1,2,3],"pad":{}}` is a 422 whose message says the function's first input "is expected to be of type LIST OF NUMBER but is here of type LIST OF (MAYBE OF NUMBER)".
A `DEONTIC` function always takes the wrapper, so, reading the code, one with such an input cannot be called at all; that part is not measured.

**Mechanism:** `liftTypeText` lifts `LIST OF a` to `MAYBE (LIST OF (lift a))` (`jl4-service/src/Backend/MaybeLift.hs:90` at `eba40d689`), and the wrapper unwraps the outer `MAYBE` but not the elements.

---

## OF-15 — on jl4-service's direct path, a string sent for a `NUMBER` or `DATE` input reaches the rule as a `STRING`

**Severity: a silent wrong answer in one shape, an unhelpful error in the other. Filed as smucclaw/l4-ide#1007; unowned.**

Found and measured as OF-13 was.
A rule that returns a `DATE` input unchanged, sent `"d":"not a date"`, answers `200 "not a date"`.
A rule that doubles a `NUMBER` input, sent `"n":"abc"`, stops on "Internal error: I encountered a type error during evaluation", which does not name the input; main and unstable answer the same (measured 2026-10-03).
On that branch the wrapper path refuses both: the date with `Parameter 'd': could not read "not a date" as a DATE`, and the number with JSONDECODE's `Expected JSON number but got: String "abc"`, which does not name the input either.

**Mechanism:** `nonMaybeValue` (`jl4-service/src/Backend/Jl4.hs:490` at `eba40d689`) makes a `STRING` literal of any string it cannot read as an enum variant or a date or time, whatever the declared type, and nothing checks it afterwards.

---

## OF-16 — on `main`, the CONSIDER exhaustiveness warning omits nested cases

**Severity: silent at check time; a CONSIDER completed as the warning asks checks clean, then fails at run time. `main` only. Filed as smucclaw/l4-ide#1030. FIXED on `main` by legalese/l4-ide#545 (merged 2026-10-14, `c6532c1d7`); #1030 closed.**

Re-measured at `c6532c1d7`: `main`'s `ok/tests/empty.golden` now lists all eight missing cases of `xx`, as four lines (`faz bar _`, `faz baz _`, `faz qux bar`, `faz qux baz`), where it listed six.

Found by the main pre-review of legalese/l4-ide#544 on 2026-10-08, and measured on `main` at `71ebf5ca1`; `jl4-core/src/L4/TypeCheck.hs` is unchanged from there to `134cf9f86`.
With `foo` = `bar | baz | qux` and `foz` = `fab | faz HAS bla IS A foo, blup IS A foo`, the `xx` of `jl4/examples/ok/empty.l4` (branches `fab` and `faz qux qux`) draws a warning that lists six missing cases, where eight are missing: it omits `faz bar qux` and `faz baz qux`.
**Witness:** `xx` with the six listed branches added, plus `#EVAL xx OF (faz OF bar, qux)`: `l4 check` says `Check succeeded.` (exit 0, no warning), and `l4 run` exits 1 with "reached a CONSIDER that has no branch for it … The typechecker's exhaustiveness warning lists all missing branches"; the REPL agrees.
`unstable` is right: its checker, from #182, lists all eight (`unstable`'s `ok/tests/empty.golden`).
On `main`, #544 moved `empty.l4` into `ok/`, so `main`'s `ok/tests/empty.golden` pins the six-case answer; fixing the checker changes that golden, and the change is the fix.

**Mechanism:** not yet read.
In this one example, the omitted cases are exactly those that agree with the written `faz` branch in the second field and differ in the first.
The fix is either `unstable`'s checker carried to `main`, or a targeted repair of `main`'s `checkConsider`.

---

## OF-17 — an `@export` or `@desc` that a rule cannot use is given to the next rule

**Severity: a silent wrong answer: the wrong rule is published, and the rule the drafter meant is not. Filed as smucclaw/l4-ide#1041; unowned.**

First seen on 2026-10-10 in clause-group annotation probes, and re-measured on 2026-10-13 on `main` `00298eb60`, `unstable` `0cfcf6960` and the head of legalese/l4-ide#545, `a55036989`.
A note written between a rule's `GIVETH` and its `DECIDE`, or above a definition in its `WHERE`, is claimed by no node, and the next rule in the file takes it.
`l4 check` says `Check succeeded.` and prints no warning.

**Witness:** `GIVEN n IS A NUMBER`, `GIVETH A NUMBER`, `@export what one does`, `DECIDE one n IS n + 1`, then a second rule `two` with no note.
Deployed to jl4-service, `GET /deployments/p/functions` returns `two` described as "what one does", and `one` is not published; `main`, `unstable` and #545 answer the same.
The same file with `@desc` gives `two` the description when it has none of its own.
An `@export` that has leaked also replaces the `@desc` that `two` carries itself; a leaked plain `@desc` does not.
With the note above a `WHERE` definition of `one` instead, `main` and #545 publish the next rule under it, and `unstable` gives it to the definition.
The probes and the table are in the issue.

**Mechanism:** all in `jl4-core/src/L4/Parser/ResolveAnnotation.hs`, line numbers at `main` `99484f2cf`.
A rule claims a note only if the note ends before the rule starts (`descPrecedesNode`, `:738-740`), and a rule's range starts at its `GIVEN`, so a note under the `GIVETH` is inside the rule.
`instance HasDesc (Expr n)` is `addDesc = pure` on `main` and in #545 (`:673-674`), so a `WHERE` definition is never offered its note; `unstable` descends into `WHERE` and `LET` since 721e91d23 (legalese/l4-ide#267), which is why it is right for `WHERE` and wrong for the `GIVETH` gap.
A note nobody claimed stays in the pool, and the next rule takes any whose start is at most 8 columns to the right of its own (`topLevelColumnSlack = 8`, `:741-742`, `:754-755`); written 11 columns in, the same note is taken by nobody.
Among several candidates `pickLeadingDesc` prefers one that begins with `export` or `default` (`:713-717`), which is how a leaked `@export` beats the next rule's own `@desc`.
For a group of clauses (#545 and `unstable`; `main` does not parse one) the note does not reach the next rule, but a group whose `@export` is written between the `GIVETH` and the first clause is not published either, and nothing says so.

---

## OF-18 — the course's loan example never adds interest to the balance, so paying late, or defaulting, costs the borrower less than paying on time

**Severity: a wrong answer in a shipped teaching example. No tool is at fault: the evaluator does what the L4 says. FIXED in the pull request that carries this line; what was chosen is under "How it was fixed" below. Not filed.**

Everything down to that heading describes the example before the fix, and its line numbers are those of `d477316e9`.

Found on 2026-12-29 while checking what `l4 explore` can see of a contract whose act carries a `NUMBER`.
Measured with an `l4` built from `unstable` at `7564896ce`; line numbers are `unstable` at `d477316e9`, where all three copies are as they were.

`` `payment obligation` `` starts `outstanding` at the principal, 25,000, and takes a whole instalment off it each time (`doc/courses/advanced/module-a3-contracts-examples.l4:170`).
An instalment is part interest, and nothing adds interest to `outstanding`, so interest paid counts as principal repaid.
The loan therefore ends when the instalments add up to the principal, not when there have been `` `the number of installments` `` of them.
The example's own terms hide this: eleven instalments of 2,256.46 come to 24,821.06, just short of 25,000, so a twelfth falls due and the total looks right.

What each course of events costs the borrower, on the example's terms (15% a year, 12 instalments), each run to `FULFILLED`:

| what the borrower does                                     | payments | total paid |
| ---------------------------------------------------------- | -------- | ---------- |
| pays every instalment on time                              | 12       | 27,077.52  |
| pays one instalment late, with the penalty                 | 12       | 27,190.35  |
| pays two instalments late, with the penalty                | 11       | 25,046.72  |
| pays nothing until in default, then the "full balance due" | 1        | 25,000.00  |

Five things follow from it, or sit beside it:

1. **Two late payments save 2,030.80.** The late branch takes the penalty off the balance as well (`:199`), so two penalties of 112.82 cover the 178.94 that the twelfth instalment was for.
2. **Default is the cheapest course, and costs no interest at all.** `` `default handling` `` asks for `outstanding` (`:211`), which is the principal less what has been paid, so whoever defaults is asked for 25,000 in all, whenever it happens.
   The module's summary calls this "Default acceleration".
3. **A longer loan ends early even when every payment is on time.** With 24 instalments of 1,212.17, the contract is `FULFILLED` after 21, which is 3,636.51 short.
   Worked out by the same arithmetic and not run: 36 instalments end after 29, and 60 after 43.
4. **An overpayment is accepted and not credited.** The guard takes any amount `>=` the instalment, and the balance falls by the instalment and not by the amount paid.
   A borrower who pays 25,000 on day 1 and then nothing is in `BREACH`.
   This one is separate from the interest: the comment beside it says "simplified".
5. **A default after the first instalment cannot be paid in dollars and cents.**
   The default act must equal `outstanding` exactly, and an L4 number is not rounded: after one instalment that is 25,000 less an instalment of 2,256.4578…, so 22,743.54 and 22,743.55 are both turned down and the borrower is in `BREACH`.
   The same amount written as the unrounded expression is taken, and gives `FULFILLED`.

**Witness:** the default, appended to a copy of `module-a3-contracts-examples.l4`; `l4 run` answers `FULFILLED`.

```l4
#TRACE `payment obligation` `the example loan` `Alice the borrower` `Bob the lender` (USD 25000) AT 0 WITH
    (WAITUNTIL 31)
    (WAITUNTIL 72)
    PARTY (`the borrower party` `Alice the borrower`) DOES `pay installment` `Bob the lender` (USD 25000) AT 73
```

For two late payments, write `(WAITUNTIL 31)` and a payment of `USD 2369.29` `AT 32`, then `(WAITUNTIL 63)` and another `AT 64`, then nine of `USD 2256.46` a day apart: it is `FULFILLED` at the ninth, and not at the eighth.

**Where it is:** three copies of the same rules, all with the subtraction at issue.

- `doc/courses/advanced/module-a3-contracts-examples.l4:170`, `:199`, `:211`
- `doc/courses/advanced/module-a3-contracts.md:180`, `:212`, `:227`
- `jl4/examples/ontology/loan.l4:170`, `:199`, `:211`

**Why nothing caught it.**
The example's traces stop after a few payments, so none reaches the end of the loan.
`l4 explore` does not help here: on a contract that calls `` `payment obligation` `` with the example's terms it stops at 1 state and 0 transitions, exit 2, because `` `the amount paid` `` holds a `NUMBER` (refused, REGULATIVE-LOWERING-SPEC R-L4) and because the `WITHIN` is a name a `WHERE` defines.

**What a fix had to decide:**

- Interest: `outstanding` becomes `outstanding * (1 + monthly rate) - instalment`, which makes it a real principal balance.
  Tried on a copy, together with the next line: the loan ends at the 12th payment and not the 11th, on time or with two late, and a loan of 24 instalments ends at the 24th and not the 23rd.
- The penalty: taken off the balance no more, so the late branch credits `` `the base payment` ``.
- Default: the amount needs rounding, or a guard, so that it can be paid; and whether the borrower owes the principal and the interest so far, or every instalment still to come. These are different contracts, and the module should say which it teaches.
- Overpayment: credited, or refused by a guard with `EQUALS`.

**How it was fixed.** ANSWERED 2026-12-29, decided by Claude, pending Meng's review:

- Interest: the balance grows by a month's interest, and then the payment comes off it. Fractions of a cent of interest are dropped.
- The last payment: the monthly payment is rounded up to the cent, and the last payment is whatever is left, so that the loan ends on it. In the example that is eleven payments of 2,256.46 and one of 2,256.37.
- The penalty is not credited to the balance.
- Default: the borrower owes the balance, its interest from the last payment to the day of default (70 days in the example), and the penalty already charged, to the cent and with `>=`. Instalments still to come are not owed.
  The penalty is in it because without it default would cost less than paying late for the last three instalments of the example (6,796.13 against 6,798.89 at the tenth).
- Overpayment: credited.
- Currency, which is not in the list above: the three guards compared numbers only, so 25,312.50 of any currency paid off the loan. They now use `` `is valid payment` ``, which the module defined and no rule called, and which no longer lets a payment be 5 cents short.
- Left as it is, and said on the page: a late payment carries the penalty and no interest for the days of delay, so paying late is dearer than paying on time in total, but a long delay early in the loan is cheap as credit. Twelve instalments each paid on the last day of the second chance come to 28,431.26 over 840 days, about 10.4% a year on a 15% loan.

| what the borrower does                          | payments | total paid |
| ----------------------------------------------- | -------- | ---------- |
| pays every instalment on time                   | 12       | 27,077.43  |
| pays one instalment late, with the penalty      | 12       | 27,190.25  |
| pays two instalments late, with the penalty     | 12       | 27,303.07  |
| pays nothing until in default, then what is due | 1        | 25,841.98  |
| pays 24 instalments on time                     | 24       | 29,091.85  |

`doc/courses/advanced/module-a3-contracts-tests.l4` runs these and three others to the end with `#ASSERT`, checks that a payment that is too late, a cent short or in another currency does not clear the loan, and `doc/test-docs.sh` runs that file.
It also checks, at each of the twelve instalments, that clearing the whole loan costs more late than on time, and more in default than late; that is shown for the example's terms and not for all terms.
Nothing checks that the three copies stay the same. They were compared by a script on 2026-12-29, and agreed.

---

## OF-19 — the course's card example took only the minimum off the balance, whatever was paid

**Severity: a wrong answer in a shipped teaching example. FIXED in the pull request that carries this line. Not filed.**

Found on 2026-12-29, while fixing OF-18, in the same module.
`` `credit payment` `` lets the cardholder pay any amount from the minimum up, but the next balance was the old one less `` `the minimum payment` `` (`doc/courses/advanced/module-a3-contracts-examples.l4:311` and `module-a3-contracts.md:437`, both at `d477316e9`).
On a balance of 1,000 with a 10% minimum, two payments of 500 left 810 owing.
Now what was paid comes off, and the two payments give `FULFILLED`, which the module shows as a `#TRACE` and `module-a3-contracts-tests.l4` asserts.

The module's other contracts were read for the same fault, an amount paid that the next step does not use: the escrow, the service contract, the delivery options, the milestones, the support agreement, the security deposit and the procurement example.
None of them carries a balance, and none has it.

---

## OF-20 — in the promissory note, one late payment ends the whole loan

**Severity: a wrong answer in a shipped example, `jl4/examples/legal/promissory-note.l4`. FIXED in the pull request that carries this line. Not filed.**

Found on 2026-12-29, while looking for OF-18 in other contracts, and measured with an `l4` built from `d477316e9`.
It was known before: the answer key of the reader experiment in `etc/lts-reader-proxy/promissory-note/truth.json` says that a late payment "ends the twelve-installment note", and adds that "a reader may reasonably expect otherwise".
Everything down to "How it was fixed" describes the note before the fix, and the line numbers there are those of `d477316e9`.
In `` `Payment Obligations` ``, the `LEST` branch for a late payment has a `WITHIN` and a `LEST` and no `HENCE` (`:102-116`), so a borrower who pays one instalment late, with the penalty, is `FULFILLED` and owes nothing more.
The file's comment on its last `#TRACE` prints the residual, `HENCE FULFILLED` included, without remarking on it.

**Witness**, appended to a copy of the file: `l4 run` answers `FULFILLED` after one payment of 2,500 on a loan whose repayments come to 27,077.49.

```l4
#TRACE `Payment Obligations` `Total Repayment Amount` AT Day (February 4 2025) WITH
    PARTY `The Borrower` DOES `pay monthly installment to` `The Lender` (USD 2500) AT Day (April 3 2025)
```

The balance there starts at the total repayment, interest included, and falls by the amount paid, so OF-18 itself is not in it.

**How it was fixed.** ANSWERED 2026-12-29, decided by Claude, pending Meng's review: the late branch has a `HENCE` that goes on with the instalments still to come, and the penalty is not taken off the balance.
Three `#TRACE`s in the file show it: the first instalment late with its penalty and eleven more on time is `FULFILLED`, 27,190.35 in all against 27,077.52 on time; one late payment and then nothing left 24,933.85 owed, and since OF-22 it ends in `BREACH`; and paying 24,821.03 of that is not enough, as it would be if the first penalty had come off the balance.
The reader experiment keeps the old note, as `etc/lts-reader-proxy/promissory-note/source.l4`, because its artifacts were cut from that note and its readers were scored on them.

**The same shape elsewhere**, a `LEST` that ends in performance while the rule goes on in its own `HENCE`.
Every `LEST` under `jl4/examples/legal` that starts another duty was read:

- `promissory-note.l4`, the late branch: this finding.
- `promissory-note.l4`, the last demand, for all outstanding debts: right to end there, since everything is paid. It had another fault, OF-22.
- `ceo-performance-award.l4:370`, forfeit the unvested shares when eligible service ends: not the shape; that rule does not go on.
- `modal-words-chosen.l4:20` and `modal-words-default.l4:19`, the landlord may post a notice when the rent is late: not the shape, since the rule does not go on. It does let the unpaid rent go; the two files exist to show the wording of the modal words.
- `modal-words-chosen.l4:26` and `modal-words-default.l4:25`, `LEST FULFILLED` when the landlord does not use a permission to enter: harmless, since nothing is owed for an unused permission.
- The other contracts there have no `LEST`.

Outside that folder, `jl4/experiments/promissory-note-amount.l4:95` and `promissory-note-tracking.l4:90` are earlier drafts of this note and have the fault. They are not mended, and say so in their first line.

---

## OF-21 — in the promissory note, the time allowed for each instalment grows, up to a year for the last

**Severity: a wrong answer in a shipped example, `jl4/examples/legal/promissory-note.l4`. FIXED in the pull request that carries this line. Not filed.**

Found on 2026-12-29, while fixing OF-20.
Everything down to "How it was fixed" describes the note before the fix.
`` `Next Payment Due Date` `` is a number of days from the date of the note: 41 for the first instalment, 71 for the second, 376 for the twelfth.
It is used as the `WITHIN` (`:96`), and a `WITHIN` counts from the act before it.
So a borrower who pays the first on day 28 has until day 99 for the second and not until day 71, and has 376 days after the eleventh payment to make the twelfth.
The delay adds up: twelve payments, each on its last allowed day, end on day 2,500 without a penalty.
`` `Default After Days Beyond Commencement` `` (`:109`) is the same kind of number, and it counts from the deadline that was missed, so the first default comes after day 102 and not after day 61.

**Witness**, appended to a copy of the file: the second payment, on day 99, is taken as on time, without a penalty; on day 100 it is late.

```l4
#TRACE `Payment Obligations` `Total Repayment Amount` AT 0 WITH
    PARTY `The Borrower` DOES `pay monthly installment to` `The Lender` (USD 2256.46) AT 28
    PARTY `The Borrower` DOES `pay monthly installment to` `The Lender` (USD 2256.46) AT 99
```

**How it was fixed.** ANSWERED 2026-12-29, decided by Claude, pending Meng's review: the due dates run from the date of the note, `` WITHIN `Next Payment Due Date` OF `Note Date` ``, and so does the end of the second chance.
So paying early or late does not move the next due date.
The instalments are due by days 41, 71, 102 and so on to 376, and a late one can still be paid, with its penalty, until 30 days after its month ends: day 61 for the first and not day 102.
An overpayment still moves the next due date, as a comment in the note intends, because the note works out how many instalments have been covered.
For this the note needed one date: `` `Note Date` `` was 4 February 2024 and no rule used it, while every `#TRACE` started on 4 February 2025. It is now 4 February 2025, the traces start on it by name, and that settles the fourth point of OF-23.
Two `#TRACE`s show it: twelve payments, each on its last allowed day, are `FULFILLED` on day 376; and a first payment on day 28 followed by a second on day 99 leaves the borrower in default.

---

## OF-22 — in the promissory note, the last demand has no deadline, so the borrower is never in breach

**Severity: a silent gap in a shipped example, `jl4/examples/legal/promissory-note.l4`. FIXED in the pull request that carries this line. Not filed.**

Found on 2026-12-29, while fixing OF-20; the reader experiment's answer key says it too.
Everything down to "How it was fixed" describes the note before the fix.
The last `LEST`, for `` `All Outstanding Debts` ``, has no `WITHIN` and no `LEST` (`:117-123`), so a borrower who stops paying owes the whole rest of the note for ever and is never in `BREACH`.
After one late payment and then nothing, the state on day 100,000 is still that demand.
The note does not say how long the borrower has, so a fix has to choose a number of days.

**How it was fixed.** ANSWERED 2026-12-29, **assumed, not ruled**: the borrower has 30 days from the demand, the note's own `` `Default After Days Not Paid Beyond Due` ``, and is then in `BREACH`.
The 30 days count from the deadline that was missed, as a bare `WITHIN` under a `LEST` does.
The `#TRACE` with one late payment and then nothing shows it: the second instalment could be paid late until day 91, and the breach comes after day 121.
With a breach at the end, the third point of OF-23 stopped being harmless: twelve payments of 2,256.45, each accepted as on time, left 9 cents owed and would have ended in `BREACH`.
So the note now counts as paid when no more than 5 cents for each instalment is left, 60 cents in all.
It is a commit of its own, so that it can be reverted alone.

---

## OF-23 — in the promissory note, four smaller things a lawyer would raise

**Severity: mostly terms that the note does not state, in a shipped example, `jl4/examples/legal/promissory-note.l4`. OPEN. Not filed; unowned.**

Found on 2026-12-29 by an independent reader of the fix for OF-20.

- **Part payments do not count.** Two halves of an instalment, both in time, leave the whole instalment owed, and the last demand cannot be paid in two parts.
- **The last demand includes interest not yet earned**, 27,190.32 from day 62 if nothing was paid, and paying early earns no rebate. The course's loan does the opposite (OF-18).
- **The 5-cent tolerance was not used to decide whether the note is paid** (`:88`). A payment of 27,077.46 on day 1 was accepted, left 3 cents owed, and the note was not `FULFILLED`. FIXED with OF-22.
- **The dates disagreed.** `` `Note Date` `` was 4 February 2024 (`:9`) and no rule used it, while every `#TRACE` started on 4 February 2025. FIXED with OF-21.

---

## Owed upstream

Filed by whoever holds GitHub write authority. **Nothing here has been posted except the rows marked FILED.**

| finding    | what to file                                                                                                                                                                                        |
| ---------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| OF-3       | New issue, and **live on a shipped doc example** rather than latent: `l4 batch`'s wrapper is scoped by the last open `§`. Witness, control and the `section-given-example.l4` instance are in OF-3. |
| OF-5       | New issue: a `WHERE` local silently shadows a section `GIVEN`; ask for a warning, not an error.                                                                                                     |
| OF-4       | No issue yet — measure first. An issue asserting a behaviour nobody has run would be the thing this file exists to prevent.                                                                         |
| OF-6       | **#948: neither close nor re-open on today's evidence.** Comment the branch split if anything at all.                                                                                               |
| OF-7       | The refusal is BUILT 2026-09-08 (`ImplicitCrossesImport`); the closure is the ruled end state and is not. See `IMPLICIT-PROPS-DESIGN.md` §11.19 and §11.22.                                         |
| OF-8       | Nothing — a toolchain decision, not a defect; it wants a PR, not an issue.                                                                                                                          |
| OF-11      | Nothing — a wording change plus a grep, not an issue.                                                                                                                                               |
| OF-12      | Nothing until it is costed; an issue asking for an unscoped tool is not a request anyone can act on.                                                                                                |
| OF-9       | Nothing until it is reproduced. It is recorded on report and says so.                                                                                                                               |
| OF-10      | Nothing — discharged (term role 2026-09-06, type role 2026-10-07); see OF-10.                                                                                                                       |
| OF-1, OF-2 | Nothing new — they live in `IMPLICIT-PROPS-DESIGN.md` §11.15, on `unstable` since #338.                                                                                                             |
| OF-13      | **FILED** 2026-10-06 as smucclaw/l4-ide#1005.                                                                                                                                                       |
| OF-14      | **FILED** 2026-10-06 as smucclaw/l4-ide#1006. **FIXED** by legalese/l4-ide#549 (35d7b63b3) on `unstable`, re-measured 2026-10-08 (wrapper path `200 6`); #1006 closed. Not on `main`.               |
| OF-15      | **FILED** 2026-10-06 as smucclaw/l4-ide#1007.                                                                                                                                                       |
| OF-16      | **FILED** 2026-10-09 as smucclaw/l4-ide#1030. **FIXED** on `main` by legalese/l4-ide#545 (merged 2026-10-14, `c6532c1d7`); #1030 closed.                                                            |
| OF-17      | **FILED** 2026-10-13 as smucclaw/l4-ide#1041. The `GIVETH` gap is live on `main` and `unstable`; the `WHERE` half on `main` only (#545 merged into `main` on 2026-10-14 with it).                   |
| OF-18      | **FIXED** on the three copies, in the pull request that carries this line. Nothing to file.                                                                                                         |
| OF-19      | **FIXED** in the same pull request. Nothing to file.                                                                                                                                                |
| OF-20      | **FIXED** in the pull request that carries this line. Nothing to file.                                                                                                                              |
| OF-21      | **FIXED** in the pull request that carries this line. Nothing to file.                                                                                                                              |
| OF-22      | **FIXED** in the same pull request as OF-21, assumed and not ruled. Nothing to file.                                                                                                                |
| OF-23      | The first two are left as they are: terms for a lender to choose. Nothing is posted.                                                                                                                |
