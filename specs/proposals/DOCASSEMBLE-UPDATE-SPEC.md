# Bringing `l4 export docassemble` up to date, and making it assemble a contract

**Status: proposal, 2026-12-12, not reviewed.
Nothing in it has landed.
This is the second pass of a spec drafted the same day.
The first pass is not in the repository; passages marked "Revision 2" say what the second pass changed, and why.
The second pass follows Meng's answers of 2026-12-12 (section 0.1) and a real run of WP0, the harness check (section 1.8).**
Written by Claude (Sonnet 5.5) for Meng's request of 2026-12-12: "launch an agent to plan such work accordingly and write a spec for proposed work on docassemble".
Home: `specs/proposals/DOCASSEMBLE-UPDATE-SPEC.md` in `legalese/l4-ide`.
Every choice made here is "decided by Claude 2026-12-12, pending Meng's review", and each default picked without a ruling says "assumed, not ruled".
Text from the first pass stands unless a "Revision 2" mark says otherwise.
Section 7 lists what could not be checked.

**Evidence legend.**
**[E]** means I ran the command or read the file myself on 2026-12-12, and the line, command or output is named.
**[W]** means I read it on docassemble.org or github.com/jhpyle/docassemble on 2026-12-12.
**[I]** means inferred from [E] or [W] facts, not observed.
**[U]** means I did not check it.
Tree: `legalese/l4-ide`, branch `unstable`, at `6831db50f8` (2026-12-11T21:30:52Z) **[E]**.
On 2026-12-12 `git diff --stat 6831db50f8 origin/unstable` over the exporter, renderer, lexer and example paths this spec cites printed nothing (`origin/unstable` then at `4e8d5cea32`), and eight of its `file:line` citations were re-read there **[E]**.
Binary: the `l4` on the author's `PATH` was a `dev` build (`l4 --version` prints `dev`), 278,999,488 bytes, dated Dec 12 07:10, `JL4_LIBRARY_PATH` unset **[E]**.
Because that variable is unset, every `l4` run below prints two "[Import Resolution] Multiple differing copies of module" warnings about `prelude` and `daydate`; I left them out of the quoted output and they do not bear on any finding **[E]**.

---

## 0.1 Revision 2: Meng's answers, and what changed (all marked "decided by Claude 2026-12-12, pending Meng's review")

Meng's words, typed 2026-12-12 in the Commons session and relayed to the author of this spec; the author did not see his transcript, so the quotations are the relay's.

| #   | Meng, as relayed                                                                                                                                                                                                                | what I did with it                                                                                                                                                                                                        | where                     |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- |
| 1   | "can we reuse code from the TNR project in the DocAssemble exporter? Ideally as we confirm idiomatic expressions we'd be able to factor that library across both codebases."                                                    | read `Nlg.hs`, `Nlg/Phrasebook.hs`, `Export/Document.hs`, `Export/Render.hs`; proposed one pure extraction (labels and type words), one new module (prompts), an optional idiom registry, and left the rest separate      | 3.8, WP11                 |
| 2   | "we don't need to hold the docassemble component to the same expectations regarding round-trip semantic fidelity so do whatever is most convenient. perhaps the TNR component can be held to that standard, but with markdown?" | relaxed the round trip for docassemble to a smoke test; proposed a Markdown back end for the Document model, shared by the TNR text and the docassemble attachment, with the strict standard attached to the TNR Markdown | 3.5, 3.9, WP6, WP12, WP13 |
| 3   | "regulative rules, i agree; let's just not forget about them as we go down the work packages."                                                                                                                                  | kept the plan (a Lossy scope note now; the document carries regulative clauses as prose later); added a "Regulative rules" column to the work-package table, so no package closes without saying what it did about them   | 3.4, 4                    |
| 4   | "ideally the question prompts can be derived from the L4 code so we only use desc if we need to override."                                                                                                                      | replaced my Q3 default: prompts are derived from names, glosses and types through the shared label code; `@desc` stays help text, and overrides only through an explicit tag                                              | 3.10, WP3, Q3             |
| 5   | on installing docassemble: "why must docassemble not be installed here? go ahead and install and upgrade as needed" (the restriction was the Commons session's own caution, not a ruling)                                       | installed `docassemble.base` 1.10.7 and 1.10.20 into two venvs and ran WP0                                                                                                                                                | 1.8, 2.4                  |

What changed that Meng did not ask for, and why:

- **Revision 1 contained one wrong claim, corrected here.** It said `Lower.hs:624` passes `target = "docassemble"` to the `@desc` tag parser.
  That line sets the fidelity report's target label.
  `parseDescText` (`jl4-core/src/L4/Export.hs:149`) consumes only flag keywords such as `@export` and `@nonexhaustive`, and `grep -n -E 'parseDescText|DescFlags' jl4-core/src/L4/Docassemble/Lower.hs` shows no per-target tag.
  The old spec reserves the tag `docassemble` (line 271) but I found no code that reads it **[E]**.
- **WP0 found that the shipped harness fails 3 of 13 examples on both docassemble versions, from stale fixture names, not from docassemble.** See 1.8.
- **Revision 1 said the renderer's model "holds finished strings, not slots" and called that the one large risk.** Reading `Document.hs` and `Nlg.hs` shows the strings are linearizations of syntax, with an in-band mark mechanism already in place for the renderer's own words; value holes are therefore smaller than I said, and a different problem (selecting branches) is the real risk (3.9).

## 0. Summary (revision 2; revision 1's items kept where they stand)

1.  **The exporter exists, is tested, and is narrower than a contract needs.**
    It turns the `@export`ed, constitutive (`DECIDE`/`MEANS`) part of one module into an interview that asks only the questions the verdict needs (section 1).
2.  **It is two months behind both of its inputs, but the behind-ness is smaller than feared.**
    Revision 2: I ran the shipped harness against docassemble.base 1.10.7 and 1.10.20.
    The two versions behave identically on every output the harness prints, and the block-key vocabulary is identical (167 keys).
    What fails is the harness's own fixtures, stale since 2026-09-13 (section 1.8).
3.  **One silent failure matters more than any missing feature.**
    A module that mixes regulative rules with an `@export`ed `DECIDE` exports with the report "(nothing lost)", and the regulative rule is simply absent from the output (section 1.7, probe P3).
    Meng agrees the rules must not be forgotten (0.1, row 3).
4.  **Document assembly today is a hand-written Markdown template, HTML only.**
    Nothing in the exporter writes contract wording, and nothing writes `.docx` (section 1.6).
5.  **Revision 2: the renderer and the exporter can share more than I thought, and Markdown is the meeting point.**
    Labels and type words are a pure extraction; prompts are a small new module; a Markdown writer for the Document model serves the TNR text, the docassemble attachment (`content:` with `${ }` holes, Word through Pandoc and a reference `.docx`), and the strict round-trip standard, which can attach to the TNR Markdown while docassemble is held only to "the interview runs and the document assembles" (sections 3.8 to 3.10).
6.  **Recommendation, in one line:** keep logic as generated `code:` blocks, carry regulative clauses as document prose through the renderer, derive prompts from the L4 code, write one Markdown back end that both the TNR text and docassemble use, and hold only the TNR Markdown to the lens laws (sections 3 and 4).
7.  **First day-sized work (revision 2):** WP0b, repair the 13 stale fixture lines in the harness (WP0 itself is done), and WP11, the pure extraction of labels and type words.

---

## 1. What exists today (all [E] unless marked)

### 1.1 Code

| piece    | file                                   | lines | what it is                                                                                                                        |
| -------- | -------------------------------------- | ----- | --------------------------------------------------------------------------------------------------------------------------------- |
| IR       | `jl4-core/src/L4/Docassemble/IR.hs`    | 349   | `DAPackage`, `DABlock` (objects, question, code, driver, screen, review), `DAAttachment`, `DAExpr` (a small Python expression IR) |
| Lowering | `jl4-core/src/L4/Docassemble/Lower.hs` | 2627  | `lowerModule :: DASideInputs -> Module Resolved -> Either [LowerError] (DAPackage, FidelityReport)` at line 531                   |
| Emission | `jl4-core/src/L4/Docassemble/Emit.hs`  | 999   | YAML by construction; one escape function for L4-derived prose; self-validation against a block-key vocabulary (lines 901-966)    |
| CLI      | `jl4/app/L4/Cli/Docassemble.hs`        | 366   | option parsing, load and check, `--output`, `--package`, `--fail-on`, the `.letter.md` trigger (lines 181-200)                    |

The module triple was added by `152e69184d` (2026-08-16) and has 16 commits in `git log` over its files (`git log --format=%h -- jl4-core/src/L4/Docassemble jl4/app/L4/Cli/Docassemble.hs | wc -l`); the last is `f1bc1018c0` (2026-12-10), which adds one `elaborateUpdates` call at `Lower.hs:529-536`.
The CLI is `l4 export docassemble FILE [-o|--output FILE] [--package DIR] [--fail-on SEVERITY]`; the old verb `l4 docassemble` was folded into `l4 export` by `281ef59d49` (2026-09-24).

### 1.2 What it consumes and produces

Input: one module's `@export`ed `DECIDE`/`MEANS` definitions, and what they reach in the same module: records, enumerations, `WHERE`/`LET` bindings, helper decisions (`specs/done/DOCASSEMBLE-EXPORT-SPEC.md` section 6, lines 401-416).
Output, bare: one YAML file with `metadata: title`, one `objects:` block, one `question:` block per input field, one `code:` block per derived variable (`reconsider: True`, `depends on:`, `sets:`), one `mandatory:` driver, one `event:` screen per verdict, a `review:` checklist, an `auto terms:` glossary when `@desc` is present (`Emit.hs:111-132`), and an `attachment:` when a template sits beside the module.
Output, `--package DIR`: a PEP 420 tree (`pyproject.toml`, `MANIFEST.in`, a generated `l4runtime.py`, the interview under `data/questions`, the `.l4` source under `data/sources`, the template under `data/templates`) (`IR.hs:302-349`).
Datatypes: BOOLEAN to `yesnoradio`, NUMBER to `number` (a Python float, advisory `DA-FLOAT`), STRING to `text`, DATE to `date`, enumeration to `radio`, `MAYBE` to an optional field or a paired "is it known" question, `LIST OF record` to a gathered `DAList` (`IR.hs:110-120`, `DOCASSEMBLE-EXPORT-SPEC.md` section 8).

### 1.3 Tests and goldens

- 13 interview goldens and 13 fidelity sidecars under `jl4/examples/docassemble/expected/` (`ls`): assume-via-fn, citations, computed-and-shadow, defaults, enum-triage, maybe-scalars, notice-letter, payload-enum, review-checklist, rodents-and-vermin, seam, statutory-age, tenant-list.
- 7 refusal fixtures under `jl4/examples/docassemble/not-ok/` (deontic-body, higher-order, maybe-empty-string, maybe-enum, name-collision, payload-name-collision, seam-ref-via-fn).
- `jl4/tests-cli/CliTest/Docassemble.hs`, 1540 lines, 65 `it "` cases in five `describe "l4 export docassemble ..."` blocks (grep count and block names).
- `jl4-core/test/TypicallyExportSpec.hs`, 141 mentions of `typically` (case-insensitive grep count).
- A behavioural harness, not in CI: `jl4/examples/docassemble/m4_acceptance.sh <l4> <python>` drives each example in `docassemble.base` in-process and compares the verdict with the L4 `#EVAL` oracle; `roundtrip_check.py` and `date_idiom_sweep.py` sit beside it.
  `grep -n -i docassemble .github/workflows/*.yml etc/verify-branch.sh` printed nothing **[E]**, so neither the gate nor CI runs it.
- (Revision 2: before WP0b the harness is red on 3 of 13 examples because of stale fixtures, 1.8.) The recorded green run is against `docassemble.base` 1.10.7 (checkout `1b6678384`, 2026-08-03; `git log -1` in a local clone of `github.com/jhpyle/docassemble` printed `1b6678384 2026-08-03`).
  The README's install recipe says `"docassemble.base==1.10.*"` (`jl4/examples/docassemble/README.md:354`), so a fresh venv today would install a newer 1.10.x than the one validated; the file notes that the validated path is the local 1.10.7 checkout (lines 358-364).

### 1.4 Docs

`doc/exports/docassemble.md` (94 lines) explains the idea and the three flags.
It never names the sibling-file trigger: `grep -n -i letter doc/exports/docassemble.md` finds only prose at lines 11 and 31, so a reader cannot learn from the user doc how to get a document.
The trigger is documented only in `jl4/examples/docassemble/README.md:88` (table row "a sibling `<stem>.letter.md`").

### 1.5 Specs that mention it

| spec                                                   | what it says about docassemble                                                                                                                                                                                                  |
| ------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `specs/done/DOCASSEMBLE-EXPORT-SPEC.md` (2055 lines)   | the design and 12 rulings R1-R12; section numbers are cited from code, so they must not be renumbered (its own status header)                                                                                                   |
| `specs/proposals/BACKEND-PORTFOLIO-SPEC.md:73,151,156` | docassemble is the "interaction" backend; "COMPLETE for the specified scope"                                                                                                                                                    |
| `specs/todo/CLI-SURFACE-SPEC.md:38,47,67`              | `l4 docassemble` became `l4 export docassemble`; R1's CLI half reversed                                                                                                                                                         |
| `specs/todo/DATE-LIBRARY-SPEC.md:105-151`              | section 3.7 holds the docassemble date idiom and its float divergence                                                                                                                                                           |
| `specs/todo/RECORD-UPDATE-SPEC.md:431,1295`            | predicted "zero new cost" because the exporter already refuses named application; confirmed by probe P4 below                                                                                                                   |
| `specs/todo/MULTILINGUAL-NLG-SPEC.md:50,677`           | "projections take a locale: ... `l4 docassemble`, `l4 render`"                                                                                                                                                                  |
| `specs/todo/NLG-TNR-ROUNDTRIP-SPEC.md:22,840`          | `.docx` with paragraph styles is the production output; "pandoc from HTML or the JSON IR + `tnr-reference.docx` styles" is the planned docx backend; not built                                                                  |
| `paper/icail/CLAIMS.md:354`                            | a claim about eight export formats (dmn, dmn-md, bpmn, openfisca, blawx, catala, docassemble, yscript) treating a record copy like the written-out record; any change to the exporter's refusals must re-run that claim's check |

`specs/proposals/LOGIC-PROGRAMMING-BACKENDS-SPEC.md`, `specs/todo/PRESUMPTION-SCENARIOS.md` and a dozen others also mention docassemble in passing (the `grep -rli docassemble` list); I read none of them in full **[U]**.

### 1.6 Document assembly today

The trigger: a file `<stem>.letter.md` beside `<stem>.l4` makes the exporter embed it as an `attachment:` block (`jl4/app/L4/Cli/Docassemble.hs:181-200`).
The template is the author's own Mako, copied verbatim into `content: |2` (`IR.hs:252-262`).
The only format is `valid formats: - html` (`Emit.hs:470-471`), because the harness venv "has `docx` and `docxtpl` but no LibreOffice" (comment at `Emit.hs:444-445`).
So today: no `.docx`, no PDF, no `docx template file:`, no `docx reference file:`, and no wording derived from L4.
I ran the example: `l4 export docassemble jl4/examples/docassemble/notice-letter.l4 -o .../out/notice-letter.yml` exited 0 and printed "assembling the letter from jl4/examples/docassemble/notice-letter.letter.md ... 2 advisory"; the report lists `DA-FLOAT` and `DA-ATTACH-MAKO` ("a template that renders to nothing produces an EMPTY letter without raising or logging anything") **[E]**.
Question prompts are the L4 identifiers: the generated block reads `question: | the landlord name` with `help:` carrying the `@desc` (`Emit.hs:178-200`, and the output of the same run) **[E]**.

### 1.7 Coverage and refusals, with five probes I ran (P1 to P5)

The refusal table is `Lower.hs:2215-2260`: `Regulative`, `Event`, `Breach`, `Lifecycle`, `RAnd`, `ROr` give `DA-DEONTIC`; `Refuse` gives `DA-REFUSE`; `Fetch`, `Post`, `Env` give `DA-IO`; `Record` and `ReadCell` give `DA-LEDGER` (all Blocking); a lambda outside `all`/`any` and a few shapes are plain errors.
The date names refused by name are `Day`, `Date to days`, `years after`, `the week after`, `the date that many years earlier`, `DATETIME`, `TIME`, `TIMEZONE`, `DATE_SERIAL`, `DATE_FROM_SERIAL`, `DATE_FROM_DMY`, `DATEVALUE`, `TODAY` (`Lower.hs:2046-2051`).
Fourteen distinct `DA-` codes occur across the two modules (grep count).
A refusal of a non-default `@export` becomes a Blocking note and that export is skipped; a refusal reached from the default export, or from a helper, fails the whole export (comment at `Lower.hs:73-82`).
The exporter does not read `@nlg` (`grep -n -i nlg jl4-core/src/L4/Docassemble/*.hs` finds nothing).
The old spec (line 271) reserves the tag `docassemble` for per-declaration overrides, but **Revision 2 correction:** I found no code that reads it (`Lower.hs:624` is the fidelity report's target label; `parseDescText`, `Export.hs:149`, consumes flag keywords only) **[E]**.

**P1, a regulative contract with no `@export`.**
`l4 export docassemble jl4/examples/legal/promissory-note.l4 -o .../promissory.yml` exited 1 with "no @export-annotated DECIDE found to compile to docassemble" **[E]**.
That is loud.

**P2, a regulative rule as the default export.**
`l4 export docassemble jl4/examples/docassemble/not-ok/deontic-body.l4` printed "in `notice obligation`: deontic/regulative rule (PARTY MUST/MAY/SHANT) has no docassemble form (and this is the default export, which must drive the interview)" **[E]**.
That is loud.

**P3, an invented module with a regulative rule and an `@export`ed date decision (the silent case).**
File: `mixed.l4`, 25 lines (printed in Appendix A), one record `Order` with two dates, one `@export DECIDE` that compares the delivery date with the effective date plus one year, and one rule `` `seller duty` MEANS PARTY Seller MUST `deliver the goods` WITHIN 30 HENCE FULFILLED LEST BREACH ``.
`l4 check` printed "Check succeeded."
`l4 export docassemble mixed.l4 -o mixed.yml` exited 0 and wrote a fidelity report that reads, in full, "fidelity report — docassemble / (nothing lost)".
`grep -c -i -E 'seller|deliver the goods|duty' mixed.yml` printed `0` **[E]**.
So the report describes the exported subset, not the module, and a regulative rule that no export reaches disappears without a note.
The same file shows the date logic compiles to `delivery_is_on_time = (o.delivery_date <= o.effective_date.minus(days=(o.effective_date.day - 1)).plus(years=1).plus(days=(o.effective_date.day - 1)))` **[E]**.

**P4, record update.**
An invented `@export DECIDE` using `c BUT WITH `months of service` IS 12` checks, and the export exits 1 with "in `discount applies`: named-argument application is not supported in v1" **[E]**.
The record update is elaborated into a construction first (`Lower.hs:529-536`), then refused as a construction, which is what `RECORD-UPDATE-SPEC.md:431` predicted.

**P5, a multi-module encoding.**
I copied a private encoding of a third-party services agreement (about thirty L4 modules, not in this repository) to a scratch directory, added `@export` above the first `GIVEN` of its `pslogic.l4` (the function `days to pay`), and ran the exporter there.
It exited 1 with "in `days to pay`: unbound reference `payment period days` (recursion, prelude functions, and unsupported builtins are not available in v1)" **[E]**.
`pslogic.l4` imports `psnouns`, `psterms1-3` and `pscover` (lines 7-11); the identifier occurs in six of its files, and I did not read which one defines it **[U]**.
I read this as: definitions in imported user modules are not followed, but it is one probe on one function, so treat it as a hypothesis for WP2 to measure **[I]**.
The scratch copy is deleted.

### 1.8 Revision 2: WP0 run for real

**What I installed (no sudo, nothing outside the folder, PyPI only).**
`uv venv --python /opt/homebrew/bin/python3.12 venv/v1107` and `venv/v11020`; `uv pip install "docassemble.base==1.10.7"` and `"docassemble.base==1.10.20"`.
Both exited 0 with no build failure; no web server, database or Redis was installed **[E]**.
Resolved versions that matter: Mako 1.3.12 (1.10.7) against 1.4.3 (1.10.20); PyYAML 6.0.3 against 6.0.4; babel 2.18.0 against 2.19.0; Jinja2 3.1.6, docxtpl 0.20.2 and python-docx 1.2.0 the same in both **[E]**.
Also on the author's machine: `pandoc 2.9.2.1`; `which soffice libreoffice` printed nothing, so there is no LibreOffice, and docassemble's PDF route is unavailable here **[E]**.

**What I ran.**

1.  `jl4/examples/docassemble/m4_acceptance.sh <l4> <venv python>` for each venv, from the repository root, read-only on the repository, `PYTHONDONTWRITEBYTECODE=1`.
2.  `roundtrip_check.py` directly on all 13 examples (bare YAML, `--quiet`), because the acceptance script covers only seven of them (`tenant-list payload-enum maybe-scalars statutory-age review-checklist notice-letter` and `citations`).
3.  The same 13 with a corrected copy of `roundtrip_check.py` (the 13-line edit described below).

**Results.**

| run                                                                   | docassemble.base 1.10.7                                            | docassemble.base 1.10.20       |
| --------------------------------------------------------------------- | ------------------------------------------------------------------ | ------------------------------ |
| `m4_acceptance.sh`                                                    | "M4 acceptance: 2 of 7 did not round-trip." exit 2, 51 s           | the same, exit 2, 52 s         |
| the two that fail                                                     | `tenant-list`, `notice-letter`                                     | `tenant-list`, `notice-letter` |
| `roundtrip_check.py` on all 13, original                              | 3 fail: `seam`, `tenant-list`, `notice-letter`; 10 pass            | the same 3                     |
| `roundtrip_check.py` on all 13, fixture names corrected               | 13 of 13 pass                                                      | 13 of 13 pass                  |
| the logs of the two versions, venv path and temp directory normalised | 0 differing lines (acceptance logs, original runs, corrected runs) |                                |

The three failures, in the harness's words:

- `tenant-list`: "interview asked for 'h.tenants[0].been_evicted', which has no fixture in case 'two adult signatories, neither evicted'".
- `notice-letter`: "interview asked for 'n.a_residential_tenancy', which has no fixture in case 'valid notice (three months)'".
- `seam`: "interview asked for 't.a_residential_tenancy', which has no fixture in case 'Complies'".

**Why (read, not assumed).**
`4921d4b6eb` (2026-09-13) "drop the doubled verb from 94 field names" renamed fields in `notice-letter.l4`, `seam.l4` and `tenant-list.l4` (`is a residential tenancy` to `a residential tenancy`, `has been evicted` to `been evicted`).
`dadf719748` (2026-09-15) regenerated the three byte goldens; a fresh export equals each committed golden (`cmp`, all three) **[E]**.
`roundtrip_check.py` was not updated: its fixtures still say `is_a_residential_tenancy` (lines 326, 336, 350, 1021, 1041, 1069 and others) and `has_been_evicted` (lines 578 to 625).
Replacing those two spellings (13 changed lines, by `sed`, in a copy) makes all 13 examples pass on both versions **[E]**.
So the "2 of 7" is stale fixtures, which the harness being outside CI and outside the gate allowed to persist for three months; it is not a docassemble 1.10.20 regression and not an exporter defect.
The repository file is untouched.

**The vocabulary check.**
The block-key list is the tuple tested at `parse.py:1947` (1.10.7) and `:1949` (1.10.20): 169 entries, 167 distinct (`event` and `confirm` appear twice).
The two sets are identical, and identical to the emitter's `daRecognisedKeys` copy (`Emit.hs:953`); the emitter's 17 block keys are a subset **[E]**.

**What else differs between the two `parse.py` files.**
20 changed lines (`diff` printed 40 `<`/`>` lines): `nota`/`aota` guards (`'nota' in self.extras and field.number in self.extras['nota']`), `str(item['label'])`, the `send question data` option, `repr(...)` quoting in `objects_from_file`, an `askfor` illegal-name check, and comments.
None touches `show if`, `attachment`, `reconsider`, `undefine`, `code` or `sets` as the exporter uses them.
The `nota`/`aota` guards are, I infer, the 1.10.13 changelog fix about the `code` form of `show if` in the question-to-data conversion **[I]**; that path is not the one the headless harness drives, which fits both versions passing.

**What this changes in 2.2.**
My revision 1 table said the 1.10.13 fix "means 1.10.7 had the defect".
The defect is in a path the exporter's harness does not exercise; whether a deployed 1.10.7 server shows it I did not test **[U]**.
The Mako upgrade (1.3.12 to 1.4.3) did not change the `citations` example, which asserts that Mako-hostile citation text survives escaping (`ROUND-TRIP OK` in both logs) **[E]**.

**Not run.**
A docassemble container (no server stack installed), PDF output, `docx` assembly through docassemble itself (WP4 does it).
The transcripts are kept in the author's scratch folder, not in the repository; Appendix B gives the commands and what they printed.

---

## 2. What "up to date" means

### 2.1 Sense (a): the L4 language has moved

| change                             | date              | evidence                                                                                        | effect on the exporter                                                             |
| ---------------------------------- | ----------------- | ----------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------- |
| section `GIVEN`                    | 2026-09-04        | `355ea0812a` touches the exporter                                                               | a commit touched it; whether behaviour was re-probed since I did not check **[U]** |
| `REFUSE`                           | 2026-09-05        | `75e08b55e4`; `Lower.hs:2233` gives `DA-REFUSE` Blocking                                        | refused by name, as designed                                                       |
| `@ref` stacking                    | 2026-10-13        | `565775d261`, `ca8753a650`                                                                      | the lowerer reads the nearest ref (`DOCASSEMBLE-EXPORT-SPEC.md:277-279`)           |
| THE JOIN, THE DEADLINE, THE ARMING | 2026-10-24        | `02ef3a876f`                                                                                    | refused as `DA-DEONTIC` (`Lower.hs:2236`)                                          |
| `TYPICALLY` on enum payload fields | 2026-11-17        | `fdaf9544a9`                                                                                    | honoured as `default:` with advisory `DA-TYPICALLY`                                |
| record update `BUT WITH`           | 2026-12-10        | `f1bc1018c0`                                                                                    | refused as a construction (probe P4)                                               |
| multi-module work                  | around 2026-12-11 | another session reported multi-file building as landed; I did not verify it in the tree **[U]** | unknown for this exporter (probe P5)                                               |

`TYPICALLY`: the keyword is still in the lexer at `jl4-core/src/L4/Lexer.hs:413` on `unstable` at `6831db50f8` **[E]**.
A commit `0499389c15` (2026-12-11) "paper: remove TYPICALLY" exists; its subject is all I read, and the one I could see touches the paper **[U]**.
Another session reported that Meng is removing `TYPICALLY` and that the work is frozen; I did not verify that **[U]**.
This plan therefore touches nothing about defaults: if `TYPICALLY` is removed, `DA-TYPICALLY` and `TypicallyExportSpec.hs` go with it, and no work package here depends on either.

Not used by the exporter at all, though the language has them: `@nlg` (never read); the `periods` and `calendar` libraries (`jl4-core/libraries/periods.l4`, `calendar.l4` exist; `Lower.hs` has no reference to them beyond the date idiom); any imported user module (probe P5).

### 2.2 Sense (b): docassemble has moved **[W]**

The exporter's pin is 1.10.7, released 2026-08-01 (CHANGELOG, github.com/jhpyle/docassemble/blob/master/CHANGELOG.md).
Tags on github.com/jhpyle/docassemble/tags show v1.10.20 at 2026-12-07T18:48:13Z as the newest; v1.10.17 is marked "Disregard this version".
From the CHANGELOG, the entries between 1.10.8 and 1.10.20 that touch what the exporter emits or relies on:

| version          | date                     | entry                                                                                                                                       | why it matters here                                                                                                                                                                                                                          |
| ---------------- | ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1.10.8           | 2026-09-07               | `_edit_button()` and `_delete_button()` gain a third positional argument, "a breaking change"                                               | the exporter emits no `table:` block, so probably none; but the plan adds tables (WP6), so use the new signature                                                                                                                             |
| 1.10.8           | 2026-09-07               | accessibility: screen readers hear "Additional fields have appeared" when a `show if` fires; radio and checkbox no longer use JavaScript    | the exporter uses `show if: code:` (`Emit.hs:207-213`); behaviour should be unchanged, but the harness never saw it                                                                                                                          |
| 1.10.13          | 2026-10-01               | "Issue with converting question to data when the `code` variant of `show if` caused a multiple choice question not to appear on the screen" | the exporter's follow-up questions for enum payloads use exactly the `code` variant of `show if`; this fix is relevant evidence, and revision 1 said it means 1.10.7 had the defect (revision 2: that path is not the headless one, see 1.8) |
| 1.10.14          | 2026-10-22               | upgraded `Mako` (and `Werkzeug`, `urllib3`, others)                                                                                         | the exporter's escaping hygiene (R9) is about Mako; the escape tests ran against the old Mako                                                                                                                                                |
| 1.10.15, 1.10.16 | 2026-10-29, 2026-11-24   | "Upgraded Python dependencies ... your interviews will need to be updated"                                                                  | generic warning; a re-run is the only evidence                                                                                                                                                                                               |
| 1.10.9           | 2026-09-12               | `editable: False` for `pdf template file` implemented differently                                                                           | not used                                                                                                                                                                                                                                     |
| 1.10.18-1.10.20  | 2026-12-04 to 2026-12-07 | security and PDF fixes                                                                                                                      | not relevant                                                                                                                                                                                                                                 |

Nothing in the changelog says the block-key vocabulary the emitter validates against changed.
**Revision 2:** I then diffed `parse.py` between the two versions and the vocabulary is identical (1.8) **[E]**.
Revision 1's conclusion was that nothing in the tree had been run against anything newer than 1.10.7.
**Revision 2:** WP0 has now run the harness on 1.10.20 (1.8); it behaves identically to 1.10.7, so the suspicion about changes 13 and 14 is not borne out for the headless path.
(Kept from revision 1: WP0 was the cheapest way to turn a suspicion into a result, and it has been run.)

### 2.3 docassemble features that matter for contract assembly and that the exporter does not use **[W]**

Source: docassemble.org/docs/documents.html, initial.html, modifiers.html, fields.html, questions.html, groups.html, fetched 2026-12-12.

| feature                                                                            | what it gives a contract                                                                                                                                                                 | exporter today                                                                            |
| ---------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| `docx template file:` on an `attachment:`                                          | Word template with Jinja2 `{{ }}` and `{% if %}`; `{%p ... %}` for paragraph-level control; tables via `{%tr for ... %}`; "relies heavily on python-docx-template" (the docxtpl library) | not used; HTML only (`Emit.hs:470`)                                                       |
| Markdown to `.docx` through Pandoc, with `docx reference file:`                    | styles, headers and footers from a reference `.docx`; the same idea as the TNR spec's `tnr-reference.docx` (`NLG-TNR-ROUNDTRIP-SPEC.md:840`)                                             | not used                                                                                  |
| `valid formats: [docx, pdf, rtf to docx]`                                          | `.docx` and PDF output from one attachment                                                                                                                                               | `html` only                                                                               |
| `{{ ... }}` formatted text in one field (`RichText`), "Inserting other DOCX files" | per-clause styled paragraphs; concatenating template files                                                                                                                               | not used                                                                                  |
| `sections:` initial block and `section:` question modifier; `progress`             | navigation bar by contract part; progress bar                                                                                                                                            | not used (`features:` is emitted only for loop limits, `Emit.hs:81-90`)                   |
| field `min`, `max`, `minlength`, `regex`, `validate`, `address autocomplete`       | input validation                                                                                                                                                                         | none emitted (`grep` for `min`, `max`, `minlength`, `regex` keys in `Emit.hs` finds none) |
| `terms:` and `auto terms:`                                                         | defined terms as popovers                                                                                                                                                                | `auto terms:` used                                                                        |
| `table:` block, `DAList` gathering, `there_is_another`                             | the list of SOWs or parties                                                                                                                                                              | `DAList` gather used, `table:` not                                                        |
| `template:` block, `DATemplate`                                                    | reusable clause text with its own subject                                                                                                                                                | not used                                                                                  |
| `language:` and `translations:`                                                    | an interview in another language                                                                                                                                                         | not used; `l4 render --lang` exists on the renderer side                                  |
| `review:`                                                                          | cover-page confirmation screen                                                                                                                                                           | used (the compliance checklist)                                                           |
| `generic object:`                                                                  | reusable questions per object class                                                                                                                                                      | considered in the old spec, not used                                                      |

An automated end-to-end test framework (ALKiln) does not appear in any of the pages I fetched (`grep -i alkiln` over the converted text found nothing); I make no claim about it **[U]**.

### 2.4 Revision 2: what WP0 settled about section 2.2

- The vocabulary the emitter validates against has not changed between 1.10.7 and 1.10.20 (1.8).
- The harness behaves identically on both versions, so the exporter's recorded green run still describes today's docassemble, with the caveat that the harness must be repaired first (WP0b).
- The Mako upgrade did not break escaping on the `citations` example.
- Open still: whether a real docassemble server (not `docassemble.base` alone) behaves the same; no container was run.

---

## 3. The plan: what a docassemble target should produce for a contract

The test document is a third-party services agreement of 165 clauses with a cover page, deadlines, thresholds and several variants, in three fictitious cases, encoded in a private archive as about thirty L4 modules; none of its text is reproduced here.
Its inputs are the cover-page values and a few event dates; its logic is date arithmetic and conditions; its text is the renderer's, 382 of 388 sentences exact against the reference, but with about half of the reference's words inside typed `@nlg` strings (leakage 52.0%); both figures are from private experiments and cannot be reproduced from this repository.
Examples below are invented: a two-party services agreement with a Delivery Date, a Cure Period and an optional escrow clause.

### 3.0 The principle: a witness must be independent

A second implementation of L4's meaning is worth something only if it does not call the first.
So the docassemble artifact should compute with its own Python, generated from L4, and should write its own text from templates generated from L4; the L4 evaluator and renderer then act as the oracle that the round trip (3.5) compares against.
That is also the stance of the existing exporter (self-contained YAML that "a stock docassemble server runs unmodified", `Docassemble.hs:2-4`).
Decided by Claude 2026-12-12, pending Meng's review: this principle governs the choices below, and it is why I recommend against a runtime call into L4 as the default (3.3).

**Revision 2.**
Meng's ruling 2 lowers the bar for docassemble: it need not meet the round-trip standard the TNR text meets.
The independence argument still decides how logic is carried (generated code blocks, not a call into L4), because that costs nothing extra; it no longer obliges a test that compares the docassemble document with the renderer's text.
That comparison stays available as an optional strict mode (3.5).
Decided by Claude 2026-12-12, pending Meng's review.

### 3.1 (i) The interview

What it should be, for the invented agreement:

- **Cover-page questions**, typed: party names (`text`), effective date (`date`), fee (`number`), periods in days (`number`), a choice among governing-law options (`radio` from an enumeration), an optional escrow clause (`yesnoradio`), a list of statements of work (`DAList` of records with a gather loop).
  All of these exist in the exporter today (section 1.2).
- **Conditional questions** come from backchaining and `show if: code:`, both already emitted.
- **Order of questions**: docassemble asks in the order a variable is first needed.
  If the document template is rendered on the last screen and its text refers to cover-page values in document order, then document order becomes question order without extra machinery **[I]**; WP5's acceptance test checks it.
- **Prompts (Revision 2, replaces revision 1's default)**: today the question text and the field label are the L4 identifier verbatim (`Lower.hs:1257`: `qLabel = l4, qText = l4`).
  Meng asked that prompts be derived from the L4 code, with `@desc` only as an override; the derivation and its cost are in 3.10, and the choice of override channel is Q3.
- **Navigation**: `sections:` from the `§` headings of the module that declares the input, and a progress bar.
  Small, cosmetic, and visible to a user, so it goes with Q3 (WP3).
- **Validation**: nothing in L4's types gives ranges or patterns.
  The reserved `docassemble` desc tag (old spec line 271) is the place for `min`, `max`, `minlength` and `regex`; that is an annotation-surface decision and is Q4.
- **Languages**: out of scope here; `l4 render --lang` plus docassemble `language:` and `translations:` is the later route (`MULTILINGUAL-NLG-SPEC.md:677`).

### 3.2 (ii) The document attachment (Revision 2: rewritten; the two "what the renderer gives" paragraphs of revision 1 are kept, the option table is replaced)

**What the renderer gives us.**
`l4 render --format json` on `jl4/examples/legal/promissory-note.l4` wrote 18,065 bytes: `{title, sections[{heading, number, groups[{blocks[...]}], subsections[...]}]}`; each block has `kind` (`rule`, `type`, `assumption`), `connector` (`means`, `consists of`, `if`, ...), `heading`, `body` with `$type` in `leaf`, `fields`, `where`, `if`, `deontic`, `all`, plus `citation`, `sentence`, `sources`, `renderedAs` **[E]**.
Counts for that file: 22 rule blocks, 9 type blocks, 2 assumption blocks; body types leaf 35, fields 17, where 2, if 5, deontic 3, all 1 **[E]**.
So the JSON carries clause text, numbering and connectives.

**What it does not give us, corrected in revision 2.**
The model behind it is `Clause`, whose terminal is `CLeaf Text` ("a terminal sentence (prose / formula)", `Document.hs:134`), with `CFields`, `CDeontic Text Text Text ...`, `CIf [(Text, Clause)] (Maybe Clause)`, `CCases`, `CTable` and others (`Document.hs:133-165`) **[E]**.
Revision 1 said values are "already inside the `Text`" and that the model has no holes.
Reading further: the text is made by linearizing syntax, not by evaluating it.
`Document.hs` imports `markedLinearizer`, `daydateLiteral`, `substituteNlgCallMarked` and `renderNlgWith` from `L4.Nlg`, and `grep -n -i -E 'fixedNow|evaluat|NOW\b' Document.hs` matches four lines, all comments (258, 403, 586, 1894) **[E]**.
The constants in the promissory-note JSON read as their source literals (`15%`, `4 February 2024` from a date literal, `` `USD` 25,000 `` from a record literal) **[E]**.
How the private test encoding puts its computed deadlines into the text (its generating script) I did not read **[U]**.
What this means: where the L4 module declares a value as an input (`GIVEN` or `ASSUME`), the renderer prints its name, as a backticked name (the linearizer's `LinVar` token, written with backticks, `Nlg.hs:178-196`), and that is the form a template needs.
The renderer already has the device for keeping such distinctions in the text: frame words are wrapped in U+FDD0 and U+FDD1, "for text that is kept and put into a language later" (`Nlg.hs:113-117`, `148-155`).
A hole mark is the same device (3.9).
The renderer has no `.docx` writer: formats are `json|plan|text|html|akn` (`l4 render --help`) **[E]**.

**Three ways to get contract wording into docassemble (Revision 2: re-sized and re-ranked).**

| option                          | how                                                                                                                                                                | self-contained? | cost now                                               | status                                                                                                                                                  |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------- | ------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A. Generated template           | the Markdown writer (3.9) emits the document with hole marks; the docassemble mode turns marks into `${ var }` and ships the Markdown as the attachment `content:` | yes             | medium (WP12 writer, WP5 marks); revision 1 said large | recommended, after the spike                                                                                                                            |
| B. Render at runtime through L4 | the interview posts its answers to a service that runs `l4 render`                                                                                                 | no              | medium plus hosting                                    | not recommended; I found no render route in `jl4-service` (`Schema.hs:66-73`; `Application.hs` has only an explorer page; other service files not read) |
| C. Hand-authored template       | `<stem>.letter.md` as today, plus `<stem>.letter.docx` through docxtpl                                                                                             | yes             | small                                                  | ship in WP4                                                                                                                                             |

The sentinel trick of revision 1 (render with unique values, then replace them) is dropped: the hole marks do the same job without its failure on derived and formatted values.
Decided by Claude 2026-12-12, pending Meng's review, assumed, not ruled (Q1): Meng's ruling 2 ("do whatever is most convenient") leaves the choice to me; A through Markdown is the most convenient route that also serves the TNR work, C stays for firms that keep Word templates, B is not built.

**The `.docx` routes in docassemble (kept, with the verified facts added).**

1.  `docx template file:` with a Word file written in Word, filled by python-docx-template (Jinja2).
    The harness venv has `docxtpl` 0.20.2 and `python-docx` 1.2.0 in both versions **[E]**.
2.  Markdown in `content:` with `valid formats: [docx, pdf]` and `docx reference file:` for styles; Pandoc converts.
    On the author's machine `pandoc 2.9.2.1` is installed and LibreOffice is not, so docx is testable here and PDF is not **[E]**.
    docassemble calls `pandoc --from=markdown+raw_tex-latex_macros` and passes `--reference-doc` (`docassemble/base/pandoc.py:301-305` in 1.10.20) **[E]**.

**Hazards of Markdown inside docassemble, all tested on 2026-12-12.**

- **A line that begins `(a)` or `(i)` becomes a Word list.** Under docassemble's own `--from` flag, my test file gave 2 `OrderedList` nodes; with `\(a\)` it gave 0, and the text stayed `(a) ...` as an ordinary paragraph **[E]**.
  The writer must escape clause markers, so that the numbering is the renderer's text and not Word's.
- **A line that begins `##` is deleted.** In Mako 1.3.12 and 1.4.3, `Template("## Heading two\n# Heading one\n...").render()` output lacks the `##` line and keeps the `#` line **[E]**.
  It is silent (no error).
  The docassemble mode must not write headings below level 1 as ATX lines (setext underlines or a `custom-style` div instead).
  Lines that begin `%`, and `${`, are Mako control and expression syntax; I tested only that `% if` works as documented, not the failure modes **[U]**.
- **Paragraph styles are reachable.** `::: {custom-style="Clause Level 2"}` produced `ClauseLevel2` as the `w:pStyle` in `word/document.xml`, and `--reference-doc` with Pandoc's default reference file was accepted **[E]**.
  How Word renders those styles I did not check **[U]**.
- **HTML-comment anchors do not reach `.docx`.** A `<!-- l4:id=... -->` line gave 0 matches in `word/document.xml` **[E]**.
  That keeps print clean and means Word anchors remain the TNR spec's deferred bookmark phase (`NLG-TNR-ROUNDTRIP-SPEC.md:542`).

**Hazards that carry over from revision 1.**
L4-derived wording in a Mako-rendered template goes through the exporter's escape function (R9.1, `escapeL4`), or a clause containing `${` or a line-leading `%` would execute.
A template that renders to nothing yields a successful empty document (`DA-ATTACH-MAKO`, 1.6); the harness asserts on content.

### 3.3 (iii) Logic that is not a question

The choice, with its trade-offs:

|                    | generated `code:` blocks (today)                                           | call the deployed service                                                                                                                                                                                                        |
| ------------------ | -------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| independence       | a second implementation: a real witness                                    | same engine: a mirror                                                                                                                                                                                                            |
| runtime dependency | none                                                                       | network, hosting, availability, version skew between the deployed L4 and the interview                                                                                                                                           |
| question pruning   | kept: Python short-circuit decides what to ask (spec section 2)            | lost: the call needs the inputs, so they are all asked first; the service's `query-plan` route (`Schema.hs:70`) could drive the order, which the old spec's M3 measured and declined (3.38% fewer questions, spec status header) |
| arithmetic         | Python floats (`DA-FLOAT`), dates through docassemble's `DADateTime` (R12) | exact rationals, L4's date semantics                                                                                                                                                                                             |
| coverage           | the fragment of section 1.7                                                | everything the service evaluates, including regulative state                                                                                                                                                                     |

Decided by Claude 2026-12-12, pending Meng's review, assumed, not ruled (Q2): keep `code:` blocks as the only mode in this plan; do not add a service mode now.
If one is wanted later, it should be a separate artifact shape flagged by a fidelity note that says the output is no longer an independent witness.
The cost of this choice is the fragment's edge: `TODAY`, the `periods` library and imported modules are outside it today (WP2 measures how much of the test document that excludes).

### 3.4 (iv) The fidelity report and the subset boundary

Two layers, kept apart:

- **Interview logic**: the constitutive subset, as today.
- **Document prose**: any clause the renderer can print, including regulative ones, because printing a clause is not obeying it.

Options for regulative rules:

| option | what it means                                                                                            | verdict                                                                                                                                                                                            |
| ------ | -------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| R-A    | keep refusing, but report every unexported rule in the module (a new note)                               | necessary whatever else is chosen; fixes the silent case of probe P3                                                                                                                               |
| R-B    | the document carries regulative clauses as prose from the renderer; the interview never drives from them | recommended: it matches what the test document needs (clauses as text, deadlines as computed dates) and needs no obligation machinery                                                              |
| R-C    | map `PARTY` to docassemble roles and obligations to events                                               | not recommended now: it needs state over time (the existing refusal text calls it "a plausible M-later mapping", `Lower.hs:2222`); BPMN export (`l4 export bpmn`) is the nearer target for process |

Decided by Claude 2026-12-12, pending Meng's review, assumed, not ruled (Q5): R-A now, R-B when WP5 or WP4's templates can carry rendered prose.
The new note: `DA-SCOPE`, one line per regulative rule, per non-exported decision with no path to an export, and per imported module whose definitions were not followed.
Severity: Lossy, so that `--fail-on lossy` fails on it, assumed, not ruled.
Risk: the 13 existing goldens' sidecars might change if any carries an unreached rule; I did not count **[U]**.

**Revision 2.**
Meng: "regulative rules, i agree; let's just not forget about them as we go down the work packages."
So R-A now and R-B later stand as the plan, and the severity (Lossy) stays assumed.
To make "not forgetting" mechanical, the work-package table in section 4 has a "Regulative rules" column: no package is done until its row says what the package did, or did not, do about them.
Decided by Claude 2026-12-12, pending Meng's review.

### 3.5 (v) The round trip (Revision 2: relaxed for docassemble; the strict standard moves to the TNR Markdown)

Meng: "we don't need to hold the docassemble component to the same expectations regarding round-trip semantic fidelity so do whatever is most convenient. perhaps the TNR component can be held to that standard, but with markdown?"

**For docassemble (WP6, now a smoke test).**

1.  The generated interview parses and assembles in `docassemble.base` (the existing harness).
2.  Every fixture case completes, and the verdict equals the `#EVAL` oracle (the existing harness, which already does this; no new work).
3.  The attachment variable exists and its content is non-empty (the pattern `roundtrip_check.py` already uses for `notice_letter.html.content`).
4.  The content contains each cover-page answer given (substring).
5.  For `.docx` output, the file opens in `python-docx` and contains paragraphs of each expected style.
6.  For a module with a regulative clause, the clause's text is in the document and no question is asked solely for it.
    Not required: comparing the document with `l4 render`, or formatting parity of dates and money.
    Decided by Claude 2026-12-12, pending Meng's review.

**Optional strict mode (revision 1's method, kept, not required).**
For a case `c`: render `c` with `l4 render --format text --fixed-now <iso>`; drive the interview with `c`'s answers; compare computed variables with `#EVAL` and the document text with the render after a stated normalisation; classify each difference as logic, formatting, wording or an unasked input.
It is worth running when someone suspects the exporter, and it is not a gate.

**Where the strict standard lives: the TNR Markdown (3.9).**
The TNR spec's standard is the lens laws (3.1: GetPut stability, PutGet fidelity, minimal diff) and the cleanroom property (3.6: `l4 ≡_B reencode (get l4)`, meaning measured by evaluation over a fact battery, not by string comparison).
Markdown suits it: a text diff checks stability and minimal diff directly, anchors are an HTML comment per block, and the text without anchors is exactly what 3.6 needs.

### 3.6 (vi) Testing

Layers, cheapest first:

1.  **Golden YAML**: byte goldens and fidelity sidecars, as today (`CliTest/Docassemble.hs`); add goldens for each new block shape.
2.  **docassemble-free check**: YAML must parse (`yaml.safe_load`) and every block key must be in the vocabulary; the emitter already self-validates against a copy of the 1.10.7 key list (`Emit.hs:901-966`), so this exists; the gap is that the list is a copy, and WP0 adds a script that diffs it against `parse.py` of the latest tag.
3.  **Pinned-library run, no server**: `docassemble.base` from PyPI in a venv, in-process (the existing harness); extend it to assemble `.docx` through docxtpl and, for Markdown routes, to call Pandoc.
    This is the layer that carries the round trip (3.5).
4.  **Container run (optional)**: the full docassemble image needs Postgres, Redis and more, none of which I measured **[U]**.
    I recommend it as an occasional manual check, not a gate: it tests the server's behaviour (sessions, the playground, `docx` and PDF conversion with LibreOffice), which layer 3 does not, and nothing else.
    I did not install or run anything of docassemble.
5.  **Placement in the gate**: the harness is not in `etc/verify-branch.sh` or CI today (section 1.3); adding it makes the gate depend on a Python venv with network access to PyPI.
    Assumed, not ruled (Q6): keep it a documented script run by a person before a release of the exporter, and make WP8 print the pinned version it ran against, so a stale pin is visible.

**Revision 2 notes on testing.**

- Layer 3 (pinned-library run) now has a recipe that I ran: `uv venv --python /opt/homebrew/bin/python3.12 venv/vX`, `uv pip install "docassemble.base==1.10.20"` (or `1.10.7`), then `m4_acceptance.sh <l4> <venv python>`; 51 to 52 seconds for the seven examples (1.8).
- The harness must be repaired before it can be trusted (WP0b); it was red on 3 of 13 for three months with nothing in CI to say so.
- Layer 2 (docassemble-free): the emitter's key list equals the vocabulary of both versions (1.8), so the check holds today; a script that re-extracts the tuple from the installed `parse.py` (the extraction I used is a regex on the `if key not in (...)` line plus `ast.literal_eval`) is a few lines and could run whenever the pin moves.
- Pandoc is present, so the Markdown writer's escaping and style hazards (3.2) can be tested in the gate-independent script; LibreOffice is not, so no PDF test here.

### 3.7 (vii) Docs and examples to write

- `doc/exports/docassemble.md`: say how to get a document (the sibling-file trigger, today only in the examples README), say what format it comes in, say which docassemble version it was tested against, add a section "what a module's report does and does not cover" once `DA-SCOPE` exists (`AGENTS.md` section 6: document each user-facing construct before closing the work).
- A new worked example `jl4/examples/docassemble/contract/` with an invented six-clause services agreement, two cases, a template, expected YAML, expected `.docx` text, and the round-trip check.
  Invented, so it can live in the repository; no third-party contract text.
- The examples README's "prove it runs" section: new pin, new date, the 1.10.20 result.
- `specs/done/DOCASSEMBLE-EXPORT-SPEC.md`: one dated line in its status header pointing to this spec; its section numbers stay (its own header says renumbering is a breaking change).
- `doc/exports/README.md` and `doc/SUMMARY.md` need no change unless a page is added (`AGENTS.md` section 6).

**Revision 2 additions.**

- Document `l4 render --format markdown` where the formats of `l4 render` are listed (I did not locate the page **[U]**), including the two modes (plain for the TNR text; `--anchors`) and the Mako and Pandoc hazards of 3.2 for anyone who pastes the output into a docassemble `content:`.
- A short reference page on prompt derivation (3.10): the table of rules, the override tag, and the statement that `@desc` remains help text.
- In `doc/exports/docassemble.md`: say that questions are worded from the L4 names and say how to override one.
- The worked example gains a generated `document.md` beside the hand-authored template.

### 3.8 Revision 2: reuse between the TNR renderer and the exporter

**What I read** **[E]**: `jl4-core/src/L4/Nlg.hs` (1624 lines), `L4/Nlg/Phrasebook.hs` (224), `L4/Export/Document.hs` (2951), `L4/Export/Render.hs` (1106), and the import lists of the docassemble modules.

**Facts that shape the proposal.**

1.  The exporter imports none of them: `Lower.hs` imports `L4.Annotation`, `L4.Elaborate`, `L4.Export`, `L4.Interchange.Fidelity`, `L4.Syntax` and `L4.TypeCheck.Environment`, and `grep -n -E 'import.*L4\.(Nlg|Export\.Document|Export\.Render)' jl4-core/src/L4/Docassemble/*.hs jl4-core/src/L4/Export.hs` prints nothing.
2.  The Phrasebook is a lexicon of frame phrases keyed by English and valued in Hebrew only: `phrasebookFor` is `Nothing` for every other language, and its header calls the Hebrew "an unreviewed draft".
    It is not a store of English idioms: the English text lives as literals in `Nlg.hs` and `Document.hs`, and the English side of the Phrasebook is only its key set.
    So the "idiomatic expressions" Meng wants to factor are not yet in one place.
3.  `Document.hs` holds, besides the Clause model, what the exporter would want for labels: `spaceCamel` (`:1293`, exported), `typeText` (`:2824`) and `builtinTypeGloss` (`:2837-2842`: NUMBER "number", INTEGER "whole number", STRING "text", BOOLEAN "yes or no", DATE "date", TIME "time", DATETIME "date and time", MONEY "amount of money", PERCENT "percentage").
    `Render.hs` holds `displayName` (TRUE reads "true", NOTHING "no value", a run-together or underscored name is spaced), `displayVars` (strips backticks), `stripBackticks` and `capitalize` (`:864-892`); none is exported.
4.  The exporter's own generated English is small: about eleven sentences (`Lower.hs:673`, `1062-1066`, `1078-1091`; the "is there at least one?" and "is there another one?" labels at `1219-1227`), plus its glossary and review wording.
    This is a line count by grep, not an exact count.

**Proposal (decided by Claude 2026-12-12, pending Meng's review).**

| what                                                                                     | from                                              | to (proposed name)                                               | who imports it                     | kind of change                                 | size             |
| ---------------------------------------------------------------------------------------- | ------------------------------------------------- | ---------------------------------------------------------------- | ---------------------------------- | ---------------------------------------------- | ---------------- |
| name display: `spaceCamel`, `displayName`, `displayVars`, `stripBackticks`, `capitalize` | `Document.hs`, `Render.hs`                        | `L4.Nlg.Labels`                                                  | `Document`, `Render`, the exporter | pure move, no behaviour change                 | small            |
| type words: `typeText`, `builtinTypeGloss`                                               | `Document.hs`                                     | `L4.Nlg.Labels`                                                  | the same                           | pure move (it needs `markFrame` from `L4.Nlg`) | small            |
| prompt and label derivation                                                              | new                                               | `L4.Nlg.Prompts`                                                 | the exporter now; the wizard later | new code, about 100 lines [I]                  | small to medium  |
| value-hole marks and a token hook                                                        | new                                               | `L4.Nlg`, beside `markFrame`                                     | `Document`, `Render`, the exporter | small addition                                 | small            |
| Markdown writer                                                                          | new                                               | `L4.Export.Render`, beside `renderText`, or `L4.Export.Markdown` | the CLI, the exporter              | new back end                                   | medium           |
| idiom registry                                                                           | literals in `Nlg.hs`, `Document.hs`, the exporter | `L4.Nlg.Idioms`                                                  | `Prompts`, the exporter            | new, with gradual migration                    | medium, optional |
| the Clause model                                                                         | `Document.hs`                                     | stays                                                            | the exporter's document part       | none                                           | none             |

**Dependency direction.**
`L4.Syntax` to `L4.Nlg` to `L4.Nlg.Labels` to `L4.Nlg.Prompts` to `L4.Docassemble.Lower`; and `L4.Nlg.Labels` to `L4.Export.Document` to `L4.Export.Render` to a new `L4.Docassemble.Document` (the part that makes the attachment).
No arrow points from `L4.Nlg.*` or `L4.Export.*` into `L4.Docassemble.*`, so no cycle can form.
`L4.Nlg` imports no `L4.Export` module (its imports are `Base`, `L4.Annotation`, `L4.Lexer`, `L4.Syntax`, `L4.Utils.Ratio`, `L4.Desugar`, `L4.Nlg.Phrasebook`, `Optics` and standard libraries), and both `Document.hs` and the exporter already sit above `L4.Export` **[E]**.

**Extraction or something larger?**
The first two rows are a pure extraction: moving roughly 60 to 90 lines and changing imports, with the eight `.render.golden` files (`jl4/examples/legal/tests/`, harness `jl4/tests/Main.hs:660`) as the guard that nothing moved **[I]**.
The rest is new code in the same package: one small module, one hook, one writer.
Nothing needs a new package, and nothing needs a refactor of the renderer.
Each new module needs a line in `jl4-core.cabal` (the exporter's modules are listed at `:145-147`, the document modules at `:188-189`, the NLG modules at `:203-204`).

**What is better left separate.**

- The Hebrew table's content and the Phrasebook mechanism for non-English frame words. docassemble translates its screens through `language:` and `translations:`; I would reuse the lookup for prompts (so a language with a phrasebook gets its type words) and not merge the mechanisms.
- The `Linearize` instances for expressions.
  They write English; the exporter lowers the same expressions to Python (`DAExpr`), with a law of its own (short-circuit order is question order).
- The `Flow`, `Body` and `Sep` layout types of `Render.hs` (`:196-217`).
  The Markdown writer should use them; they need not move.
- Mako and YAML escaping (`escapeL4`), which is docassemble's.
- `L4.Export.Shape`, already shared with the schema code (`FunctionSchema.hs`, `JsonSchema.hs`) and not about wording.

**The idiom registry, Meng's "as we confirm idiomatic expressions".**
`L4.Nlg.Idioms` would list each phrase with where it is used and a status, proposed or confirmed, the confirmation being a human act with a date.
A test would assert that every phrase in it has a Phrasebook entry for each language that has a table, or sits on an explicit "untranslated" list (the Phrasebook header already says a missing phrase is reported, not hidden).
I recommend starting with new phrases only: the prompt frames and the exporter's eleven sentences.
I do not recommend migrating the existing literals in `Nlg.hs` until the renderer's owners agree, because ten feature requests that change the same wording code are open (smucclaw/l4-ide#1142 to #1146 and #1148 to #1152, all open when checked with `gh issue view` on 2026-12-12) **[E]**.

### 3.9 Revision 2: a Markdown back end for the Document model

**What it is.**
`l4 render --format markdown`: one more case in `L4/Cli/Render.hs` (`data RenderFormat = FmtJson | FmtPlan | FmtText | FmtHtml | FmtAkn` at `:50`, the dispatch at `:212-216`) and one more writer beside `renderText` (`Render.hs:447`, about 95 lines) and `renderHtml` (`:568`, about 165 lines).
I estimate 100 to 150 lines, because the writer can use the same `Flow` layout **[I]**.

**Mapping.**
A section becomes a heading; a block's heading and connector become a lead-in; `CAll`, `CAny`, `CIf`, `CCases`, `CDeontic`, `CTable` and `CFields` go through `Flow` to paragraphs with the renderer's own markers as escaped literal text; a table becomes a pipe table; each paragraph kind is written as a Pandoc `custom-style` div so that Word gets distinct paragraph styles.
The hazards in 3.2 (list markers, `##` under Mako, anchors in Word) are the writer's test list.

**Holes: revision 1's WP5 risk, re-sized.**

- **H1, value holes** (an input's or derived variable's value in a sentence).
  The linearizer writes a mark pair around the name of an input, in the manner of `markFrame` (`Nlg.hs:148-155`).
  `renderTokens` already takes a hook for frame tokens (`Nlg.hs:182`), so a hook of the same shape for `LinVar` tokens can write the marks for names in a given set; the set rides in `ExportConfig` (`Document.hs:84`).
  The text, HTML, JSON and AKN writers strip the marks as they strip frame marks.
  The docassemble mode replaces a marked name by `${ var }`, where `var` is the identifier the interview already uses (`pyIdent`), or the variable of the code block that derives it.
  Cost: small to medium **[I]**.
  It does not format values: a date as `4 February 2024` or money as `USD 25,000` needs a per-type formatter, and I did not test how docassemble's `format_date` can be made to match **[U]**.
- **H2, selection** (include a clause or a branch only when an answer says so).
  `CIf` carries prose conditions, `CIf [(Text, Clause)] (Maybe Clause)` (`Document.hs:138`), not machine-readable ones, so selection cannot be derived from `Clause` alone.
  Options: (a) not supported in the first version, the text stating the rule as the rule does, since an `IF` printed as prose is the clause and not a switch; (b) `Block` gets an optional guard naming a boolean variable the exporter already lowers, with the JSON unchanged when it is absent, and the source of the guard in L4 is an annotation decision (Q8); (c) a parallel walk of the syntax, which would duplicate the exporter's lowering.
  My default is (a), after WP2 measures how many blocks of the test encoding's three cases differ other than by value substitution.
  **H2 is now the real unknown, not H1.**
- **Inputs as `GIVEN` or `ASSUME`.** Holes exist only where the module declares the cover page as inputs; the private test encoding keeps it as constants in per-case `values*.l4` files, so a hole-bearing template needs a module whose cover page is inputs.
  That is an encoding convention, not a renderer change; the invented example in WP5 uses a record `GIVEN`.

**How the Markdown serves docassemble.**

1.  As `attachment: content:`, the Markdown with `${ }` holes, with `valid formats: [docx, pdf]` and `docx reference file:` naming a `tnr-reference.docx` under `data/templates`, the file the TNR spec already plans (`NLG-TNR-ROUNDTRIP-SPEC.md:840`).
    HTML stops being the only format.
2.  As the generated counterpart of the hand-authored `.letter.md`: the trigger could also accept a `<stem>.document.md` that `l4 render` wrote.
3.  Later, a `Jinja` hole mode (`{{ var }}`) would feed `docx template file:` through docxtpl; not proposed now.

**Can the TNR Markdown be held to the TNR round-trip standard while docassemble is held to less?
Yes.**

- The lens laws (TNR spec 3.1): stability and minimal diff are plain text diffs on Markdown; anchors (3.2) are an HTML comment per block, switched on by `--anchors` and off by default because "the text format carries none, which is what 3.6 needs".
  PutGet needs the ingestion half (`put`), which is not built, and I do not propose to build it here.
- The cleanroom property (3.6): `get` is the Markdown without anchors.
  Experiment E3 already ran a version of it with blind readers and encoders on generated text (private experiment notes: the reader 25 of 31 with 6 undetermined, the encoder 26 passes, 4 refusals and 1 failure).
- Checkable now, with no ingestion (WP13): determinism (render twice, equal bytes); stability across a no-op; minimal diff under a one-constant mutation, where the diff must touch only the changed block and renumbering.
- docassemble is held to "the interview runs and the document assembles" (WP6).
  Because its template comes from the same writer in another hole mode, the text properties checked on the TNR Markdown carry to it by construction; nothing independent is claimed for it.
  Decided by Claude 2026-12-12, pending Meng's review, assumed, not ruled (Q10): anchors off by default.

### 3.10 Revision 2: prompts derived from the L4 code (replaces revision 1's Q3 default)

Meng: "ideally the question prompts can be derived from the L4 code so we only use desc if we need to override."

**What is available to derive from** **[E]**: the input's name (a backticked identifier such as `the landlord name`); its declared type; an `@nlg` herald on the name when present (`decideNlg`, `promoteHeadInputNlg`); the type words (`builtinTypeGloss`); the enclosing record and field.
**The constraint**: the renderer "never rewrite[s] an author's words" (`146484da50`, 2026-11-01; I read its subject line only).
A prompt may frame an author's name; it may not conjugate it. "written notice was given" must not become "Was written notice given?".

**Derivation rules** (decided by Claude 2026-12-12, pending Meng's review; assumed, not ruled):

| field type            | label and prompt                                                                                                     | example (invented)                |
| --------------------- | -------------------------------------------------------------------------------------------------------------------- | --------------------------------- |
| BOOLEAN               | the capitalised display name, answered Yes or No                                                                     | "Written notice was given"        |
| NUMBER, INTEGER       | the display name and the type word in brackets                                                                       | "Months of notice given (number)" |
| DATE                  | the display name and "(date)"                                                                                        | "Delivery date (date)"            |
| STRING                | the display name                                                                                                     | "The landlord name"               |
| enumeration           | the display name; each choice is the display name of its constructor                                                 | "Governing law"                   |
| MAYBE                 | as the inner type, then the paired question "the label, is it known?", through an idiom                              |                                   |
| LIST OF record        | "the label, is there at least one?" and "is there another one?", today's literals (`Lower.hs:1219-1227`) made idioms |                                   |
| `@nlg` herald present | the herald, its slots shown by their display names                                                                   |                                   |

**Override.**
`@desc` stays what it is today: the `help:` line and the glossary source, so no golden's `help:` line moves.
A prompt override needs an explicit channel.
Two readings of Meng's sentence: (A) any `@desc` overrides the derived prompt; (B) only an explicit tag does.
I recommend (B): `@desc` is already written everywhere as a description for APIs and agents ("The address of the let property"), and reading it as a prompt would make derived prompts rare, which is the opposite of the request.
Under (B) the channel is the tag the old spec reserved for this backend (`DOCASSEMBLE-EXPORT-SPEC.md:271`), for instance `@desc docassemble prompt ...`; no code reads it today (section 1.7), so WP3 implements it, `prompt` first.
The tag name and syntax are Q3, because a neutral spelling that the TNR renderer and the wizard could also read is possible.

**How many goldens change.**
All 13 of 13, under these rules.
The 13 goldens hold 50 prompt blocks, and 44 of them begin with a lowercase letter; every golden has at least one such prompt (the six that begin with a capital are all in `rodents-and-vermin.yml`), so capitalising alone changes every file, and number and date prompts change further.
Counted from `jl4/examples/docassemble/expected/*.yml` (per-golden counts in Appendix A) **[E]**; I did not build the derivation.
The variable names and block ids do not change (they come from `pyIdent`), so the harness fixtures, keyed by variable, are unaffected; how many of the 65 CLI test cases assert on prompt text I did not count **[U]**.
The change belongs in its own commit that can be reverted alone, with the goldens regenerated by `l4 export docassemble ... -o`.

**Languages.**
The Phrasebook carries the type words in Hebrew (`number`, `date`, `yes or no` and the rest, `Phrasebook.hs`), so prompts can be localised through the same lookup when their frame words are marked; the Hebrew is an unreviewed draft, so I claim nothing about quality.

---

## 4. Work packages, in order (Revision 2: rewritten; WP0 is done, WP0b and WP11 to WP13 are new, WP3, WP5 and WP6 are re-scoped, and a "Regulative rules" column is added to every row)

Sizes: small is at most a day, medium is two to five days, large is more than a week.
Estimates, unmeasured, except where I cite a measurement.
"Regulative rules" says what the package does, or does not, do about them, so that none is forgotten (Meng, 3.4).

| WP       | what                                                                                                                                                                                                                                                                                                                               | size                | depends on                                    | acceptance                                                                                                                                                                                                                                 | Regulative rules                                                                                                                                                                                 |
| -------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **WP0**  | Re-run the shipped harness on current docassemble and diff the key vocabulary. **DONE 2026-12-12 (1.8).**                                                                                                                                                                                                                          | done                | none                                          | `m4_acceptance.sh`: 2 of 7 on both 1.10.7 and 1.10.20, cause stale fixtures; 13 of 13 pass on both with the fixtures corrected; vocabulary identical (167 keys); transcripts in `run/`                                                     | none tested: the harness drives no regulative input                                                                                                                                              |
| **WP0b** | Repair the 13 stale fixture lines of `roundtrip_check.py` (`is_a_residential_tenancy` and `has_been_evicted`, lines 326 to 625 and 1021 to 1069), and make `m4_acceptance.sh` run all 13 examples, not seven.                                                                                                                      | small               | none                                          | 13 of 13 pass on 1.10.7 and on 1.10.20; the README's "prove it runs" section names the pin and the date                                                                                                                                    | none                                                                                                                                                                                             |
| **WP1**  | `DA-SCOPE` note: list regulative rules, decisions no export reaches, and imported modules not followed, in the fidelity report.                                                                                                                                                                                                    | small               | Q5 for the severity (Lossy, assumed)          | `mixed.l4` (probe P3) reports `seller duty` instead of "(nothing lost)"; `--fail-on lossy` exits non-zero on it; each changed golden sidecar explained in the commit                                                                       | **this is the package**: it names every regulative rule the export does not carry                                                                                                                |
| **WP2**  | Measure coverage on the real test document: run the exporter over each plausible `@export` target of the private test encoding and tabulate refusals by cause. **Revision 2 adds:** for the test encoding's three cases, count the blocks whose text differs other than by value substitution (this decides whether H2 is needed). | small               | none                                          | one table: functions tried, exported, refused, causes (imports, `TODAY`, `periods`, regulative, other); one number for H2                                                                                                                  | counts the regulative rules per module of the test encoding and how many no export reaches (the only count I have is 21 `@nlg` rule sentences of class DEONTIC in a private review's leak table) |
| **WP11** | **New.** Pure extraction of name display and type words into `L4.Nlg.Labels` (3.8).                                                                                                                                                                                                                                                | small               | none; coordinate with the renderer's owners   | `cabal build`; `jl4-test` with the eight `.render.golden` files unchanged; the diff is moves and imports only                                                                                                                              | none; the moved code is what prints `CDeontic` unchanged                                                                                                                                         |
| **WP3**  | **Re-scoped.** Prompts derived through `L4.Nlg.Prompts` (3.10); `sections:` from `§`; progress bar; the explicit override tag.                                                                                                                                                                                                     | small to medium     | WP11; Q3 ruled (visible output change, bench) | 13 of 13 goldens regenerated in a commit that reverts alone; harness 13 of 13; no `help:` line changes; the tag overrides one prompt in a new fixture                                                                                      | prompts are made only for inputs an export reaches; an input read only by a regulative rule gets none and is named by WP1's note                                                                 |
| **WP12** | **New.** `l4 render --format markdown`: writer, CLI case, goldens beside the `.render.golden` files, Pandoc smoke script (3.9).                                                                                                                                                                                                    | medium              | WP11                                          | a golden per `Clause` constructor; after Pandoc with docassemble's flag, 0 `OrderedList` nodes; a docx whose paragraphs carry the `custom-style` names; no line of the Mako mode begins `##` or `%` unless intended                        | a golden for `CDeontic`, with its window and its hence and lest branches                                                                                                                         |
| **WP4**  | Docx for hand-authored templates: `<stem>.letter.docx` through docxtpl, and `valid formats: [docx, pdf]` with `docx reference file:` for Markdown.                                                                                                                                                                                 | medium              | WP0b                                          | the invented example assembles to a `.docx` for two cases; a template that renders empty fails the harness; PDF is not tested here (no LibreOffice)                                                                                        | none: a hand-authored template may carry regulative prose, but the exporter does not read it                                                                                                     |
| **WP5**  | **Re-scoped.** Holes: H1 value-hole marks and the docassemble hole mode (`${ }`), on the invented agreement with a record `GIVEN` cover page; H2 is measured (WP2), not built.                                                                                                                                                     | medium              | WP12; Q1                                      | after Mako with a case's answers, the template equals the TNR Markdown of the same case (a test of the writer against itself, not a claim about docassemble); question order equals first-reference order in the template **[I]**, checked | a `CDeontic` block prints with holes in its party, act and window; no obligation logic                                                                                                           |
| **WP6**  | **Relaxed.** Smoke test (3.5): the interview assembles, fixtures complete with the `#EVAL` verdicts, the attachment is non-empty and holds each answer, and a docx opens.                                                                                                                                                          | small               | WP4 or WP5                                    | passes on the invented example; a deliberate break (an answer not interpolated) fails it                                                                                                                                                   | asserts that a regulative clause's text is in the document and that no question is asked solely for it                                                                                           |
| **WP13** | **New.** TNR Markdown lens checks: determinism, no-op stability, minimal diff under a one-constant mutation, `--anchors`.                                                                                                                                                                                                          | medium              | WP12                                          | three checks on three legal examples that have `.render.golden` files; the mutation diff touches only the changed block and numbering                                                                                                      | the mutation corpus includes a deontic rule (a changed `WITHIN` number)                                                                                                                          |
| **WP7**  | Imports: follow imported user modules so a multi-file encoding exports.                                                                                                                                                                                                                                                            | large               | WP2 says it is needed                         | probe P5's `pslogic` copy passes the unbound-reference refusal and either exports or refuses at a different, named boundary                                                                                                                | DA-SCOPE names regulative rules of imported modules, with the module                                                                                                                             |
| **WP8**  | Whole document: generate the Markdown for the whole test agreement and assemble its three cases.                                                                                                                                                                                                                                   | large               | WP5, WP6, WP7                                 | the document assembles for the three cases; the share of blocks that differ from `l4 render` is recorded, not promised                                                                                                                     | regulative clauses carried as prose (R-B); the count is reported                                                                                                                                 |
| **WP9**  | Docs and examples (3.7).                                                                                                                                                                                                                                                                                                           | small, with each WP | each WP                                       | `./doc/test-docs.sh` with the worktree's `l4` first on `PATH` passes (`AGENTS.md` section 6)                                                                                                                                               | the user doc states the boundary                                                                                                                                                                 |
| **WP10** | Optional: a container run recipe.                                                                                                                                                                                                                                                                                                  | medium              | WP4                                           | a documented manual procedure; not a gate                                                                                                                                                                                                  | none                                                                                                                                                                                             |

**Order.**
WP0 is done.
WP0b, WP1, WP2 and WP11 can run in parallel (none needs a ruling except WP1's severity).
WP3 follows WP11 and a ruling on Q3. WP12 follows WP11. WP4, WP5 and WP13 follow WP12. WP6 follows WP4 or WP5. WP7 and WP8 follow WP2's numbers.
WP9 goes with each package.
WP10 is last, if at all.

**The first that could be done in a day: WP0b**, then WP11 and WP1.
WP0b repairs what WP0 found; nothing else can claim "the harness is green" until it is done.

---

## 5. Open questions for Meng, each with a recommended default (Revision 2: updated for Meng's answers)

None of these is ruled unless it says so.
Q1, Q3, Q4 and Q8 change what a reader of the output or an author sees, so by the house rule they belong on a bench; Q2, Q6, Q9 and Q10 are scope decisions I would make myself and revert alone if you disagree.

| Q   | question                                                                                                                                              | recommended default                                                                                                                                                           | status and cost of the default                                                                                                                                                              |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Q1  | Where does contract wording come from?                                                                                                                | A through the Markdown writer (the generated document), C (hand-authored docx or Markdown) kept, B (runtime call into L4) not built                                           | **answered in substance by Meng's ruling 2** ("do whatever is most convenient"); I read it as this default; cost: until WP5, the document wording is hand-written                           |
| Q2  | How is non-question logic carried?                                                                                                                    | generated `code:` blocks only; no service mode                                                                                                                                | open; cost: the fragment's edge (`TODAY`, `periods`, imports, floats)                                                                                                                       |
| Q3  | **Replaced.** Prompts derived from L4 names, glosses and types through the shared code (3.10); how does an author override one?                       | the derivation of 3.10; `@desc` stays help text; override only through an explicit tag, `@desc docassemble prompt ...` (reading B); a neutral tag spelling is the alternative | open; all 13 goldens change, 44 of 50 prompt lines at least by capitalisation                                                                                                               |
| Q4  | May the same reserved tag carry `min`, `max`, `minlength` and `regex` later?                                                                          | yes, `prompt` first, `min` and `max` after                                                                                                                                    | open; a new annotation surface to document and test                                                                                                                                         |
| Q5  | Regulative rules: a Lossy `DA-SCOPE` note now, and later the document carries regulative clauses as prose while the interview never drives from them? | yes                                                                                                                                                                           | **agreed by Meng** (0.1 row 3: "regulative rules, i agree; let's just not forget about them"); the severity Lossy is still my assumption; goldens whose modules hold unreached rules change |
| Q6  | Is the harness a gate or a script?                                                                                                                    | a script, now with a smoke test (WP6) and the pin printed                                                                                                                     | open; a stale pin or stale fixtures can persist unseen between runs, as WP0 showed                                                                                                          |
| Q7  | Record the 1.10 series and the exact tag in the generated header instead of "1.10.7"?                                                                 | yes                                                                                                                                                                           | open; the header changes in every golden; WP0 now supports it (1.10.7 and 1.10.20 behave the same)                                                                                          |
| Q8  | **New.** Variant clause selection (H2, 3.9): first version?                                                                                           | not supported; measure the need in WP2 first                                                                                                                                  | open; if the test encoding needs it, WP5 grows by a guard design and an annotation                                                                                                          |
| Q9  | **New.** Shared-module names (`L4.Nlg.Labels`, `L4.Nlg.Prompts`, optional `L4.Nlg.Idioms`), and sequencing with the renderer's open requests.         | one small extraction pull request first (WP11); no idiom registry until prompts have proved the shape                                                                         | open; a collision with open renderer work is possible                                                                                                                                       |
| Q10 | **New.** Anchors in the Markdown: off by default, `--anchors` for lens tests?                                                                         | yes                                                                                                                                                                           | assumed, not ruled                                                                                                                                                                          |

---

## 6. Choices made in this spec (Revision 2; all "decided by Claude 2026-12-12, pending Meng's review")

| choice                                                                                                           | status                                                                                              |
| ---------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| a witness must be independent, so logic is generated Python; but no test is required to prove it for docassemble | assumed, not ruled (Q2; relaxed by Meng's ruling 2)                                                 |
| keep `code:` blocks; no service mode in this plan                                                                | assumed, not ruled (Q2)                                                                             |
| the document comes from the Markdown writer (A), hand-authored templates kept (C), no runtime call (B)           | follows Meng's ruling 2; assumed, not ruled in detail (Q1)                                          |
| regulative rules: R-A now, R-B later; the `Regulative rules` column in every row                                 | Meng agreed with the plan (Q5); severity Lossy assumed                                              |
| prompts derived by the rules of 3.10, override by an explicit tag, `@desc` stays help                            | follows Meng's ruling 4; the rules and the tag are assumed, not ruled (Q3)                          |
| `L4.Nlg.Labels` as a pure extraction first, `L4.Nlg.Prompts` new, `L4.Nlg.Idioms` optional                       | assumed, not ruled (Q9)                                                                             |
| value holes by in-band marks, not by changing `CLeaf`                                                            | assumed, not ruled                                                                                  |
| variant selection not in the first version                                                                       | assumed, not ruled (Q8)                                                                             |
| Markdown anchors off by default                                                                                  | assumed, not ruled (Q10)                                                                            |
| the harness stays a script, with a smoke test                                                                    | assumed, not ruled (Q6)                                                                             |
| WP order and sizes                                                                                               | estimates, unmeasured                                                                               |
| nothing here touches `TYPICALLY`                                                                                 | its removal is reported by another session, not verified in the tree; `Lexer.hs:413` still lexes it |

---

## 7. What I could not check (Revision 2: updated; resolved items are listed first)

**Resolved by WP0 and by the revision-2 reading.**

- Whether the harness passes on 1.10.20: run; same as 1.10.7; fails on stale fixtures (1.8).
- Whether the block-key vocabulary changed: it did not (1.8).
- Whether Pandoc exists: yes, 2.9.2.1; LibreOffice does not (1.8).
- What the `docassemble` desc tag accepts: nothing reads it (1.7, corrected).
- Whether the renderer's model can take holes: the strings are linearizations of syntax and a mark mechanism exists (3.2); I did not build one.

**Still not checked.**

- **A real docassemble server or container.** Only `docassemble.base` ran; no web stack, no Redis, no database, no PDF.
- **`docx` assembly through docassemble itself.** I ran Pandoc with docassemble's flag on test Markdown, not docassemble's own attachment path.
- **How Word renders the `custom-style` paragraph styles.**
- **Mako failure modes beyond `##`.** `%` at line start, `${` unclosed, `<%`: the `##` deletion is the one I tested.
- **Date and money formatting parity** between docassemble (`format_date`, `currency`) and the renderer.
- **The cost of the `LinVar` hook and the mark pair.** I read `renderTokens` and `markFrame`; I did not build either.
- **How the private test encoding's script puts computed deadlines into its text**, and the format of its case files.
- **How many blocks of the test encoding's three cases need variant selection** (H2): WP2 measures it.
- **The number of regulative rules in the test encoding**, and whether any of the 13 examples is regulative.
  The only figure I have is 21 `@nlg` rule sentences of class DEONTIC in a private review's leak table.
- **How many of the 65 CLI test cases assert on prompt text**, and how many goldens `DA-SCOPE` would change.
- **Whether multi-file support landed** (another session's report only) and probe P5's reading (one function, one copy).
- **Whether `TYPICALLY` has been removed from the language**: `Lexer.hs:413` still lexes it; the rest is another session's report.
- **Meng's words** are quoted as the Commons session relayed them, which is where he typed them.
- **ALKiln or a published schema for docassemble YAML**: not in the pages I fetched.
- **Other specs that mention docassemble in passing**: listed by `grep -rli`, not read.
- **Third-party text.** None of the third-party agreement used for testing is quoted; the examples are invented.
- **Pages fetched (all GET, nothing sent):** docassemble.org/docs.html, docs/documents.html, initial.html, modifiers.html, questions.html, fields.html, objects.html, groups.html, interviews.html, code.html, background.html, config.html, packages.html, playground.html, functions.html, legal.html (200), docs/templates.html (404); github.com/jhpyle/docassemble/tags and /blob/master/CHANGELOG.md (200); PyPI through `uv` for `docassemble.base` 1.10.7 and 1.10.20 and their dependencies.
  I read only the parts cited and ran keyword searches over the rest.

---

## Appendix A. Commands run and what they printed (abridged)

All with `JL4_LIBRARY_PATH` unset and the dev build above; outputs went to the author's scratch folder.

```
l4 export docassemble jl4/examples/docassemble/statutory-age.l4 -o out/statutory-age.yml
  exit 0; 106 lines; report: "fidelity report — docassemble / (nothing lost)"
l4 export docassemble jl4/examples/docassemble/notice-letter.l4 -o out/notice-letter.yml
  exit 0; 147 lines; 2 advisory: DA-FLOAT, DA-ATTACH-MAKO; "assembling the letter from ...notice-letter.letter.md"
l4 export docassemble jl4/examples/docassemble/tenant-list.l4 -o out/tenant-list.yml
  exit 0; 105 lines; 2 advisory: DA-FLOAT, DA-REVIEW-LIST
l4 export docassemble jl4/examples/docassemble/enum-triage.l4 -o out/enum-triage.yml
  exit 0; 1 advisory
l4 export docassemble jl4/examples/legal/promissory-note.l4 -o out/promissory.yml
  exit 1; "no @export-annotated DECIDE found to compile to docassemble"
l4 export docassemble jl4/examples/docassemble/not-ok/deontic-body.l4
  exit 1; "in `notice obligation`: deontic/regulative rule ... (and this is the default export, which must drive the interview)"
l4 export docassemble probe/mixed.l4 -o probe/mixed.yml
  exit 0; "(nothing lost)"; grep -c -i -E 'seller|deliver the goods|duty' mixed.yml  ->  0
l4 export docassemble probe/bw.l4 -o probe/bw.yml
  exit 1; "in `discount applies`: named-argument application is not supported in v1"
l4 export docassemble <scratch copy of pslogic.l4 with @export on `days to pay`>
  exit 1; "unbound reference `payment period days` (recursion, prelude functions, and unsupported builtins are not available in v1)"
l4 render jl4/examples/legal/promissory-note.l4 --format json -o out/promissory.render.json
  exit 0; 18065 bytes
```

The probe of P3, `mixed.l4`, invented for this spec (the other outputs stay in the author's scratch folder):

```l4
IMPORT prelude
IMPORT daydate

DECLARE Order HAS
  `effective date` IS A DATE
  `delivery date` IS A DATE

DECLARE Party IS ONE OF
  Seller
  Buyer

DECLARE Act IS ONE OF
  `deliver the goods`

@export Whether delivery is on time
GIVEN o IS AN Order
GIVETH A BOOLEAN
DECIDE `delivery is on time` o IF
  o's `delivery date` AT MOST Date (DATE_DAY (o's `effective date`)) (DATE_MONTH (o's `effective date`)) ((DATE_YEAR (o's `effective date`)) PLUS 1)

`seller duty` MEANS
  PARTY Seller
  MUST `deliver the goods`
  WITHIN 30
  HENCE FULFILLED
  LEST BREACH
```

## Appendix B. Revision 2: commands run and what they printed (abridged)

```
uv venv --python /opt/homebrew/bin/python3.12 venv/v1107 ; uv venv ... venv/v11020
uv pip install --python venv/v11020/bin/python "docassemble.base==1.10.20"    exit 0
uv pip install --python venv/v1107/bin/python  "docassemble.base==1.10.7"     exit 0
  Mako 1.3.12 / 1.4.3; PyYAML 6.0.3 / 6.0.4; babel 2.18.0 / 2.19.0; Jinja2 3.1.6, docxtpl 0.20.2, python-docx 1.2.0 (both)
bash jl4/examples/docassemble/m4_acceptance.sh <l4> venv/v1107/bin/python
  "M4 acceptance: 2 of 7 did not round-trip."  exit 2   (tenant-list, notice-letter)  51 s
bash ... venv/v11020/bin/python
  the same, exit 2, 52 s; the two logs, venv path and temp dir normalised: 0 differing lines
roundtrip_check.py x 13 examples, original, both versions: seam, tenant-list, notice-letter exit 1; the other 10 exit 0
roundtrip_check_fixed.py (sed: is_a_residential_tenancy -> a_residential_tenancy, has_been_evicted -> been_evicted; 13 changed lines): 13 of 13 exit 0, both versions
cmp fresh export vs expected/*.yml for notice-letter, seam, tenant-list: identical
vocabulary: parse.py:1947 (1.10.7), :1949 (1.10.20): 169 entries, 167 distinct, duplicates event and confirm; sets equal; equal to Emit.hs daRecognisedKeys
diff parse.py 1.10.7 1.10.20: 20 changed lines (nota/aota guards, str(label), send question data, repr quoting, askfor name check)
pandoc 2.9.2.1; which soffice libreoffice: nothing
pandoc --from=markdown+raw_tex-latex_macros -t native: "(a)" lines 2 OrderedList nodes; "\(a\)" 0
pandoc custom-style div: w:pStyle ClauseLevel2, ClauseLevel3; --reference-doc accepted
pandoc docx of a file with an HTML-comment anchor: grep -c 'l4:id' word/document.xml  ->  0
Mako Template("## Heading two\n# Heading one\n...").render(): the "##" line is absent from the output (1.3.12 and 1.4.3)
```

Prompt blocks per golden (blocks, lowercase-initial): assume-via-fn 2, 2; citations 3, 3; computed-and-shadow 2, 2; defaults 3, 3; enum-triage 1, 1; maybe-scalars 6, 6; notice-letter 6, 6; payload-enum 3, 3; review-checklist 4, 4; rodents-and-vermin 10, 4; seam 3, 3; statutory-age 2, 2; tenant-list 5, 5.
Total 50 and 44.
