# Red team: corpus measurements of section `GIVEN` as factoring, props as filling

Reviewer id: `corpus`. Date: 2026-11-30.
Proposal measured: `specs/todo/SECTION-GIVEN-FACTORING-PROPOSAL.md` in `/Volumes/transcend/src/l4wt/section-given-factoring` at `e9f22290b`.
Commons measured: `legalese/commons` at `c70407275`.
How verified: parsed ASTs from `redteam/l4-snapshot ast`, run with `JL4_LIBRARY_PATH` unset, walked by my own scripts; witnesses hand-read at the `file:line` cited.
The proposal is not built.
Every sentence of the form "under the proposal, X" is my reading of the rule I quote, not an observation.

## 1. Verdict

**WEAKENS.**
Filling works where the caller already holds the value: a fill from the caller's own same-named input would be right for 99.1% of such slots in canon and 97.3% in commons, and for 153 of 154 binders.
But layer 1 gives every rule in a section a same-named source it never had.
So 3–12% of the call sites that pass a factored input today pass something else, and those sites go silent if their argument is ever dropped.
F4 then has two exits: give 26–30% of rules with inputs an input they never read, or bring back the read-set that §3.2 says the proposal retires.

## 2. Method, with the blind spots first

**Blind spots that bound every number below.**

1. **Every factoring number is counterfactual.**
   - Canon has no section `GIVEN` (0 of 61 files).
   - Commons has one, in 1 of 10,884 files: `subjects/sg/income-tax-act-1947/encodings/household-ya2026/sg-household-tests-proofs.l4:14`.
   - Both counts come from a perl grep for a `GIVEN` line directly after a `§` line (`corpus/secgiven.pl`), and both match the proposal's own count at its line 49.
   - So I measure what factoring would do to programs written without it; authors writing for it might lay out their sections differently.
   - Commons notes say why for some subjects. `subjects/ca/old-age-security-act/encodings/legalese-sonnet-5.5/NOTES-oa2.md:413` reads: "REFUSE, BECAUSE, section GIVEN, TYPICALLY, sets and ASSUME are not used (not accepted by 1.6.98, per the brief)".
   - 49 commons `.l4` headers say "TARGET COMPILER: main. No REFUSE, no section GIVEN, no TYPICALLY…".
   - That is what the notes say, not a compiler fact I checked.
   - Why canon has none is unchecked.
2. **The commons sample is fixture-heavy.**
   - I took one random `.l4` per subject directory (`subjects/<jurisdiction>/<act>`): 915 subjects, seed 20261130, list in `corpus/list-commons.txt`.
   - 446 of the 915 are tests or cases files by name, and 194 have no top-level definition.
   - The sample has 29,077 calls from directives and 4,818 from rule bodies.
   - Do not scale its numbers linearly to 10,884 files.
3. **Resolution is by spelling on a parsed AST, not by the type checker.**
   - Types are compared as printed strings.
   - Scope is built by my walker from: the caller's `GIVEN`s; section inputs; `WHERE`/`LET` locals; lambda and `CONSIDER` pattern binders; and the fields of record-typed inputs.
   - Fields are opened only where the field name is unique, per `doc/reference/syntax/field-opening.md`.
   - Imports are resolved for the same file and one level of importer-relative sibling files only.
4. **Mixfix calls are mapped to inputs by the definition's `AppForm` template.**
   - Extraction failed on 4 `ok/` files: `section-scoping-import-qualified`, `section-scoping-fun-overload-below-untyped`, `quoted-sections` and `section-scoping-typectx-rebind-order`.
   - It failed on 0 files in legal, canon and commons.
5. **`@export` is detected by a 6-line window above each definition.**
   - Checked against `@export` lines in the source (`corpus/exportcheck.py`): legal 1 = 1, canon 91 = 91.
   - The commons sample has 909 flagged against 906 lines, with 3 files over by one each.
6. **"The most common shared input" of a file is picked mechanically.**
   - In some files it is a utility parameter that no author would factor, such as `haystack` in canon `contracts/payments/sg-miles-card/classify.l4`.
   - Where it matters, I re-ran the measurement restricted two ways: to inputs declared by at least 5 rules, and to inputs of a declared (non-primitive) type.
7. **The B class** is another value passed while a same-named, same-typed name is in scope.
   - It is classified by script, and I hand-read every B site in canon and legal and a sample in commons.
   - The hand reading moved `WHERE` aliases of an opened field into the right-fill column. In canon this is `sg/succession/cleanroom/wills-act.l4:1143`, where `` `the instrument` `` is a `WHERE` alias of the field `the will` (:1147).
   - In commons it is `mdit.l4` `FAGI` and `ito-il26-regulations.l4:216` `the whole`.
8. **`jl4/examples/legal/` holds only 8 files now.**
   - Most hand encodings moved into the canon mirror (61 files), some of them agent-written cleanroom files.

Scripts and raw outputs are in `redteam/corpus/`.

- `extract.py` and `aggregate.py` produce `report-*.txt` and the M1, M3, M4, M5 and M6 rows.
- `bodyslots.py` and `bysource.py` produce the M2 rows.
- `callshape.py` produces the fully-fillable calls row.
- `migr2.py`, `migr2-ge5.py`, `migr2-declared.py` and `migr3.py` produce §3.3 and corpus-1.
- `m4-sensitivity.py` produces the F4 sensitivity.
- `typesplit.py` produces corpus-3.
- `noev-sample.py` produces the corpus-8 sample.
- `exportcheck.py` produces the `@export` check.
- The per-file extractions are in `out2/`.

## 3. Results

### 3.1 Corpora

| corpus                            | files | lines   | top-level rules | application nodes | extraction failures |
| --------------------------------- | ----- | ------- | --------------- | ----------------- | ------------------- |
| `legal/`                          | 8     | 1,841   | 137             | 397               | 0                   |
| canon mirror                      | 61    | 67,602  | 3,499           | 12,469            | 0                   |
| commons sample (1 per subject)    | 915   | 219,527 | 12,257          | 51,937            | 0                   |
| `ok/` (feature tests, low weight) | 442   | 25,478  | 2,189           | 4,883             | 4                   |

### 3.2 The six measurements

| #   | measurement                                                                                       | legal               | canon                                             | commons sample                            |
| --- | ------------------------------------------------------------------------------------------------- | ------------------- | ------------------------------------------------- | ----------------------------------------- |
| M1  | `GIVEN` slots / distinct names                                                                    | 111 / 40            | 2,602 / 934                                       | 17,205 / 12,186                           |
| M1  | (name, type) pairs shared by ≥2 rules in a file / slots they cover                                | 17 / 80             | 337 / 1,993 (77%)                                 | 2,311 / 7,247 (42%)                       |
| M1  | caller groups passing DIFFERENT values to same-named inputs of two callees, vs one value          | —                   | 13 vs 381                                         | 61 vs 454                                 |
| M2  | body-call argument slots into known rules                                                         | 183                 | 12,669                                            | 10,064                                    |
| M2  | … same-named value passed (a fill is right)                                                       | 56 (31%)            | 2,054 (16%)                                       | 3,684 (37%)                               |
| M2  | … other value, same name and type in scope (an omission is silent)                                | 11, all self-calls  | 42 (27 + 15 self-calls)                           | 166 (86 + 80 self-calls)                  |
| M2  | … other value, same name at another type (loud)                                                   | 0                   | 16                                                | 34                                        |
| M2  | … name not in scope at the caller (an omission is loud)                                           | 116 (63%)           | 10,557 (83%)                                      | 6,180 (61%)                               |
| M2  | calls from rules with inputs where every argument is fillable                                     | 31 of 75 (41%)      | 1,355 of 2,240 (60%)                              | 2,306 of 4,240 (54%)                      |
| M2  | fill from the caller's own same-named `GIVEN`: right / silent-wrong / other type                  | 46 / 0 / 0          | 1,857 / 6 / 10                                    | 3,341 / 71 / 21                           |
| M2  | fill from an opened record field: right / silent-wrong / other type                               | —                   | 4 / 20 / 6                                        | 75 / 13 / 3                               |
| M2  | directive argument slots (no scope; every omission loud)                                          | 88                  | 8,927                                             | 75,635                                    |
| M3  | names bound at two or more types within one file                                                  | 4 names, 2 files    | 11 names, 8 files                                 | 69 names, 48 files                        |
| M4  | rules with inputs that would get an unread input: each-own-section / whole file                   | 13 of 49 / 34 of 70 | 281 of 1,093 (26%) / 749 of 1,561 (48%)           | 901 of 2,997 (30%) / 5,249 of 7,345 (71%) |
| M4  | `@export`s that would get an unread input: each-own-section / whole file                          | 0 of 1 / 0 of 1     | 13 of 81 / 21 of 89                               | 87 of 372 / 588 of 873                    |
| M4  | directives using a definition that would carry an unread input (each-own-section)                 | 13 of 31            | 701 of 2,660                                      | 633 of 1,299                              |
| M5  | lambda / pattern binders                                                                          | 0 / 13              | 135 / 125                                         | 95 / 366                                  |
| M5  | binders whose body calls a rule with a same-named input: slots passing the binder / another value | 0 / 0               | 67 / 0                                            | 87 / 1                                    |
| M6  | positional calls to rules (same file + imported + from directives)                                | 123 same-file       | 8,766                                             | 33,796                                    |
| M6  | named (`WITH`) calls to rules                                                                     | 0                   | 0 (`WITH` appears only on constructors: 624 + 17) | 204, in 2 files, all in `#ASSERT`s        |
| M6  | positional calls to prelude or library functions                                                  | —                   | 2,575                                             | 11,447                                    |

Notes on the table:

- **Comparing with earlier counts.** The "17 names bound at more than one type" of `PROPS-REDTEAM-2026-09-03.md` §2.3 was measured on a different corpus, so it does not compare one to one with the M3 row.
- **Fixtures are excluded from the M1 "different vs one value" row.**
  - Callers with no inputs give 73 different values in canon.
  - In commons they give 1 different and 1 same.
- **The `ok/` feature tests are reported apart:**
  - 1,305 slots, 735 names and 177 shared pairs;
  - 27 names at two or more types, in 15 files;
  - `GIVEN`-sourced fills: 127 right, 4 silent-wrong;
  - each-own-section unread inputs: 150 of 482 rules with inputs (31%);
  - binders: 15 of 15 right (`corpus/report-ok.txt`).
- **Section inputs inside `ok/`.** 51 `ok/` files have a section `GIVEN` that reaches a rule (56 by the perl grep). Their calls pass no argument for it today, so M2 does not see those inputs; the current implementation's goldens are the evidence there, not my scripts.

### 3.3 Factoring each file's most common input: what happens to the calls that supply it

This is the default configuration, F2, under which only section inputs are sinks.
The table counts every call site, in a rule body or a directive, that supplies the input which would be factored.
It covers only files where at least two rules declare that input.

| corpus  | which inputs are factored                  | scope            | argument can be dropped (the fill gives the same value) | must be written `WITH`; silent if left out | must be written `WITH`; caller outside the scope, loud if left out | directive: must be written `WITH`, loud if left out |
| ------- | ------------------------------------------ | ---------------- | ------------------------------------------------------- | ------------------------------------------ | ------------------------------------------------------------------ | --------------------------------------------------- |
| canon   | every file's most common input             | each-own-section | 1,031                                                   | 140 (12.0%)                                | 87                                                                 | 2,149                                               |
| canon   | every file's most common input             | whole file       | 1,031                                                   | 227 (18.0%)                                | 0                                                                  | 2,149                                               |
| canon   | only if declared by ≥5 rules               | each-own-section | 1,022                                                   | 53 (4.9%)                                  | 19                                                                 | 2,059                                               |
| canon   | only if of a declared (non-primitive) type | each-own-section | 993                                                     | 30 (2.9%)                                  | 14                                                                 | 2,021                                               |
| commons | every file's most common input             | each-own-section | 1,485                                                   | 151 (9.2%)                                 | 101                                                                | 1,025                                               |
| commons | every file's most common input             | whole file       | 1,485                                                   | 252 (14.5%)                                | 0                                                                  | 1,025                                               |
| commons | only if declared by ≥5 rules               | each-own-section | 1,114                                                   | 98 (8.1%)                                  | 54                                                                 | 377                                                 |
| commons | only if of a declared (non-primitive) type | each-own-section | 1,271                                                   | 89 (6.5%)                                  | 21                                                                 | 390                                                 |

- **Percentages.** Each is the silent count as a share of the silent and droppable sites together.
- **Concentration in canon.** 87 of canon's 140 silent sites are `classify.l4`'s `haystack`.
- **Concentration in commons.** 50 of the commons 151 come from three fixture files: `pmo-corporation.l4` (20), `pha-civil-cases.l4` (19) and `smo-corporation.l4` (11).
- **The fairer figures.** For inputs an author would plausibly factor, they are the restricted rows: 3–8%.

## 4. Findings, most severe first

### corpus-1 (serious): layer 1 manufactures fill sources the program never had

**Claim.**

- **The mechanism.**
  - Under the default (F2), only section inputs are sinks, and factoring an input into a section gives it to every definition in the section.
  - A rule that today passes some other value for that input then has a same-named, same-typed name in scope: its own factored input.
- **The scale (§3.3).**
  - At the narrowest scope, canon has 140 call sites (12%) and commons 151 (9%) that pass something other than a same-named value for the factored input.
  - Restricted to inputs declared by at least five rules, or to inputs of a declared type, the share is 3–8%.
- **Why M2 understates it.**
  - That is several times the M2 rate for non-recursive calls: canon 27 of 2,070 slots (1.3%) and commons 86 of 3,695 (2.3%).
  - The reason is that M2 counts only names the caller already has.

**The rules I read it from.**
§3.1: "A `GIVEN` under a section heading is shorthand for writing that `GIVEN` on every value definition in the section and its subsections."
§3.2: "each keyword-only input the use does not supply is filled, at check time, from a name in scope at the use with the same name and the same type."

**Witnesses.**

- **Canon `contracts/payments/sg-miles-card/posb-passion.l4:381-385`.**
  - `` `cl.5 — the transaction is at a Participating Store` txn `` passes ``(txn's `merchant`)`` to four callees, each declaring `m IS A Merchant` (:312, :325, :343, :357).
  - Factor `m`, and this rule acquires an `m` it never reads.
  - On my reading, dropping ``(txn's `merchant`)`` would fill the callee from that `m`, not from the transaction.
- **Canon `sg/succession/sg-wills.l4:1101` and `:1113`.** Fixture constants pass a named will as `w`: `` `a properly executed will` `` and `` `a will attested by three witnesses` ``.
- **Commons `subjects/au/customs-tariff-act-1995/encodings/baseline-2026-10/cta-importer.l4:108`.** `classification ← the tariff classification`.
- **Commons `subjects/au/private-health-insurance-act-2007/encodings/baseline-2026-10/phi-cover.l4:181`.** `d ← the 1 July before(day I take out hospital cover)`.
- **Commons `subjects/au/jurisdiction-of-courts-cross-vesting-act-1987/encodings/baseline-2026-11/jcca-party.l4:224`.** `c ← from`.

**Silent or loud.**

- **Existing calls are safe.** On my reading of "a section input is never given by position" (§3.1), an existing positional call that is not migrated is an arity error, which is loud.
- **The hazard is an argument deleted, not one rewritten as `WITH`.** It can happen in the migration or in any later edit.
- **For a caller that only acquires the name by factoring, the outcome depends on F4:**
  - "dropped if unread": the omission makes the caller read the input, so its signature grows and every `#EVAL` of it fails loudly for want of a value;
  - "demanded": its `#EVAL`s already supply a value, probably a placeholder because the author knew it was unread, and the omission consumes that placeholder silently;
  - "optional": silent.
- **For a caller that already declares the name, the omission is silent whatever F4 says.** There are 60 such commons sites, 21 of them self-calls (`migr3.py`).

**Cheapest repair.**

- A fill whose source is a section input that the filling rule does not otherwise read gets a warning at the call ("filled from a section input this rule never reads").
- The migration tool rewrites every non-pass-through site as `WITH` and never deletes one.

### corpus-2 (serious): F4 is not a free fork; every answer but "demanded" brings back the read-set

**Claim.**

- **Each-own-section scope**, the most favourable to the proposal:
  - rules with inputs that get one they never read: 281 of 1,093 in canon (26%) and 901 of 2,997 in commons (30%);
  - definitions of every kind: 500 of 1,312 in canon (38%) and 1,206 of 3,302 in commons (37%).
- **Whole-file scope:** 48% of canon rules with inputs and 71% of commons.
- **Outward effects at each-own-section scope:**
  - 13 of 81 canon `@export`s and 87 of 372 commons `@export`s would carry such an input;
  - 701 of 2,660 canon directives and 633 of 1,299 commons directives use a definition that would.
- **Robustness.** Restricting to inputs declared by at least five rules leaves the share at 26% in both corpora at each-own-section (`m4-sensitivity.py`).

**The rules quoted.**
§3.1: "At an `@export` and at a top-level `#EVAL` it would demand a value nobody uses."
§3.2: "This also retires the read-set `R(f)` as a semantic notion."

**What follows, on my reading.**

- **"Demanded"** gives a quarter or more of the rules an input they never read, and, through corpus-1, turns placeholder values into silent wrong answers.
- **"Optional" or "dropped"** needs the set of inputs a rule reads through fills and callees. That is `R(f)` again, computed after elaboration.

**Silent or loud.**
"Demanded" is loud at an `#EVAL`.
At an `@export` it is a schema change that the service caller cannot tell apart from a real input.

**Cheapest repair.**
Rule F4 as "dropped from the elaborated signature if not read after filling".
Replace §3.2's sentence with "the read-set is a computed property of the elaborated signature, not a scoping rule".

### corpus-3 (serious under F8 or the F2 marker, minor under the default): misfills concentrate in short-named inputs of primitive type

**Claim.**

**Commons, by input type and name length** (fills from non-field sources, non-recursive calls; `typesplit.py`):

| input                                         | slots | silent-wrong fills |
| --------------------------------------------- | ----- | ------------------ |
| name of one or two characters, primitive type | 152   | 51 (33.6%)         |
| name of one or two characters, declared type  | 823   | 8 (1.0%)           |
| longer name, primitive type                   | 1,151 | 12 (1.0%)          |
| longer name, declared type                    | 1,481 | 2 (0.1%)           |

"Primitive" means `NUMBER`, `DATE`, `BOOLEAN` or `STRING`, or a `MAYBE` or `LIST` of one.

**Canon** shows the same pattern on far fewer sites: 2 of 10 short-named primitive inputs are wrong, against 0.1–1.1% for the other three kinds.

**Name length alone is the wrong test.**
Short names of declared types fill well (`d : Deceased person` in 83 canon rules, `m : Merchant`, `w : Will`), and so do the 130 short-named binders of §6.

**The commons sibling evidence** (61 caller groups passing different values to same-named inputs) consists mostly of date and arithmetic helpers.
A seeded sample of 12 was all of that kind: `the lesser of` and `the greater of` over `a`, `b` and `x`, and `the day n days after` over `n`, `d` and `the day`.

**Witnesses.**

- **Commons `subjects/au/national-redress-scheme-for-institutional-child-sexual-abuse-act-2018/encodings/baseline-2026-11/nrs-dates.l4:113-115`.**
  - `` `the day` b `is before` a `` passes `b` for the callee's `a`, and `a` for its `b`.
- **Commons `subjects/sg/hdb-flat-schemes-as-published/encodings/naive-2026-10/hdb-flat-schemes.l4:180`.**
  - It passes `(y PLUS 1)` for `y` and `((m PLUS 3) MINUS 12)` for `m`.
- **Canon `sg/succession/sg-isa.l4:235` and `:248`.**
  - They pass `` `the nearest surviving generation among` people `` for `people`, and `portion DIVIDED BY count stocks` for `portion`.

**Silent.**
A same-typed wrong fill passes the check.

**Why the default is spared.**
Such helpers become sinks only if someone factors their inputs into a section.
Under F8, every one of them is a sink.

**Cheapest repair.**
Under F8 or the F2 marker, do not fill an input that has both a name of one or two characters and a primitive type.
Alternatively, require the marker per input, as F2 already proposes.

### corpus-4 (serious for F8 only): migration to named-only is about nine thousand canon sites, with no corpus precedent

**Claim.**

- **Canon positional rule calls: 8,766.** They are 3,855 same-file, 386 imported, and 3,752 + 773 from directives.
- **Canon named rule calls: 0.** `WITH` appears only on record constructors (624 + 17). For example, `` `a teacher` WITH `` is a `DECLARE` record at canon `il/ofek-hadash-2008/ofek-catala.l4:79`.
- **The commons sample** has 33,796 positional rule calls and 204 named ones, all in two files' `#ASSERT`s.
- **Prelude and library calls** add 2,575 positional calls in canon and 11,447 in the commons sample, if they are not exempt.

**Witness of where named calls help.**
Commons `subjects/uk/child-benefit-rates-regulations-2006/encodings/legalese-sonnet-5.5/cbr-cases-seat.l4:272` names 23 inputs in one `#ASSERT`.

**Loud.**
On my reading, an unmigrated positional call is an error once positional calls are withdrawn.

**Cheapest repair.**
Keep positional calls as sugar for rules of one input and for mixfix templates, whose keywords already label the arguments.
2,271 of the 3,953 same-file commons calls have one argument.

### corpus-5 (minor): a fill on a self-recursive call loops

**Claim.**
Self-calls that pass another same-typed value for a same-named input number 15 in canon, 11 in legal and 80 in the commons sample.
46 of the commons 80 pass a value derived from that input (`n MINUS 1`, `` `father of` p ``).
Wherever such an input is a sink, an omitted argument is filled with the unchanged input.

**Witnesses.**

- Canon `us/regcf/regcf.l4:725`: ``(`annual cycles` MINUS 1)``.
- Legal `british-citizen-act.l4:117-118`: `` `father of` p `` and `` `mother of` p ``.
- Commons `subjects/au/federal-court-rules-2011/encodings/baseline-2026-11/fcr-dates.l4:72`.

**Loud at evaluation, silent at check.**
The probe is `corpus/probe-selfrec.l4`, in which `` `count down from` n `` calls itself with `n`.
`l4-snapshot run` stopped it after 6.65 s, with rc=1, printing "I stopped evaluating: it took more than 10000000 steps".
A call that is never forced never reports.

**Cheapest repair.**
Never fill an argument of a call to the rule being defined, or to one in its recursive group; require the argument to be written.

### corpus-6 (minor): two of the five `legal/` files in the §8 parity bar use a section `GIVEN` as a module-wide assumption, which is not factoring

**Claim.**

- **`british-citizen-act.l4`.**
  - Its function-typed inputs `` `mother of` ``, `` `father of` `` and the others are declared in `§§ Assumptions` (`legal/british-citizen-act.l4:3-8`).
  - That subsection holds no value definition.
  - They are used in the sibling `§§ Expanded version` (:103), at :117-121.
- **`promissory-note.l4`.**
  - `NaN` and `NO_COLLATERAL` are declared in `§§ Type Definitions` (`legal/promissory-note.l4:225-227`).
  - They are used at :15, under `§ Promissory Note`, and at :300, under `§§ Useful Functions`.
- **Both check today.** `l4-snapshot check` printed "Check succeeded" with rc=0 for each.

**On my reading of §3.1**, the input reaches "Every value definition in the section and below".
Those uses are out of scope, so the files fail to check.

**Loud.**

**Cheapest repair.**
Before running the parity twins, move each `GIVEN` to a heading that encloses its uses.
Or keep a module-level assumption form for function-typed inputs, which is R0's term half; §8 says that half would otherwise have no replacement.

### corpus-7 (minor): opened record fields are rarely a needed source, and their wrong fills are tautologies

**Claim.**

- **Canon.**
  - 4 opened-field fills would be right.
  - Of the 20 that would be wrong, 19 are comparisons in `contracts/payments/sg-miles-card/dbs-yuu.l4` against a named merchant (for example `:625`, `` `the transaction is at` txn `Singtel` ``).
  - The 20th is the `wills-act.l4:1143` alias, which a fill gets right.
- **Commons.**
  - The 75 right fills were all already written as explicit projections, for example `` the work's `the kind` `` at `subjects/au/copyright-act-1968/encodings/baseline-2026-10/ca-ownership.l4:527`.
  - About 11 of the 13 wrong ones are `WHERE` aliases of the field, which are right on a hand read (`mdit.l4:413-439`, `ito-il26-regulations.l4:216`).

**Silent but implausible.**
Dropping the merchant from "is the transaction at merchant X" makes the question its own answer.

**Cheapest repair.**
Keep fields as sources, and extend §5's mitigation, "warn when a fill's source is a local or a lambda binder", to opened fields.

### corpus-8 (minor): the §5 claim fails for offence elements that recur across offences, and for role-generic helper inputs

**Claim.**
§5 says: "So in L4 a shared name is usually a shared referent."
It holds as "usually": 381 caller groups pass one value and 13 pass different values in canon, and the commons split is 454 against 61, where most of the 61 are helpers (corpus-3).

**Hand sample of 14 canon pairs with no call evidence** (seed 11):

- About 5 are subject inputs: the case file, `the deceased was Muslim`, `m : Merchant`, `card` and `child`.
- About 9 are role-generic fixture-builder or utility inputs: `habitually resident` (canon `uk/bna-1981/bna.l4:797` and `:813`), flat-cards `miles`, cheatsheet `spend`, intestate `the taker`, probate `the marriages`, and regcf-denovo `the day`.

**Seeded sample of 15 commons pairs** (seed 15), drawn from the 848 pairs that no rule-body call supplies:

- 9 are the same referent, for example `the question arises in Scotland` across the three limbs of s 541 in `subjects/uk/companies-act-2006/encodings/legalese-sonnet-5.5/coa13-ch1-shares.l4:79-95`.
- 4 are role-generic helper inputs: `w`, `g3`, `m` and `predicate maximum fine`.
- 2 are offence elements with different referents:
  - `` `knowingly gave false information` `` for the s 6 offence and for the s 7 offence (`subjects/sg/national-registry-of-diseases-act-2007/encodings/naive-2026-10/nrda-registry.l4:119` and `:134`);
  - `wilful` and `` `complied in time` `` for two different notices, under s 21(3) and s 25(1) (`subjects/sg/control-of-plants-act-1993/encodings/naive-2026-10/cpa-plants.l4:197` and `:201`).

**Canon's worst witness** is `sg/succession/cleanroom/guardianship-of-infants-act.l4:253-269`.
Its helpers take `parent : MAYBE Person`, and they are called at :767/:769 and :776/:778 with the father for one and the mother for the other.

**Silent only if the inputs are factored above the boundary between them.**
In `nrda-registry.l4` the two offences already sit under separate headings: `§§ 6 -- the manager's duty to notify` at :102 and `§§ 7 -- further information` at :127.
Each-own-section factoring keeps them apart (R3's sibling rule).

**Cheapest repair.**
Teach authors to factor at the narrowest heading that holds every use.
Keep §5's mitigation that shows every fill in the IDE.

### corpus-9 (minor): the same name at different types is mostly loud and mostly parallel roles

**Claim.**

- **Counts.** Within one file, 11 names in 8 canon files, 69 names in 48 commons files and 4 names in 2 legal files are bound at two or more types.
- **Short names.** 6 of the canon names and 36 of the commons names are one or two letters.
- **Lifts of one type.** 3 in canon and 6 in commons are `MAYBE` or `LIST` lifts of the same type. For example, `the date` is `MAYBE(DATE)` at canon `sg/succession/cleanroom/wills-act.l4:645` and `DATE` at :689.
- **The descriptive cases are parallel roles.**
  - `the offence` is `PersonOffence` at `subjects/sg/internationally-protected-persons-act-2008/encodings/naive-2026-10/ippa-offences.l4:115` and `PropertyOffence` at :134.
  - `facts` takes nine types in `subjects/ch/or-1911/encodings/legalese-sonnet-5.5-art-336/or336-art336.l4`.
  - In canon, the penal code's `f : Theft Facts` receives `f's theft` from a caller whose `f` is `Robbery Facts` (`sg/penal-code-1871/theft-378-379.l4:285`, `:353`, `:367`).

**Loud under either F3 reading.**
No canon or commons rule input has a `TYPICALLY` (see F7), so a skipped fill ends in an error too.

**Cheapest repair.**
None needed beyond F3's choice.

## 5. Forks

**F1 (sources). Recommend R2 reopened: the caller's own inputs, `WHERE`/`LET` locals, and lambda and pattern binders.**

- **Deciding reason.**
  - Fills from the caller's `GIVEN`s would be right in 1,857 of 1,873 canon slots and 3,341 of 3,433 commons slots.
  - Fills from `WHERE` locals would be right in 105 of 105 canon slots and 97 of 104 commons slots; my walker could not read the type of the other 7.
  - Fills from binders would be right 153 times in 154.
- **R2 as ruled fills almost nothing in this corpus.** Canon has no section input, and the commons has one file with one.
- **Opened fields** can stay as sources, with a warning (corpus-7).
- **The proposal's own figure.** §3.2 cites 195 of 312 cross-section calls that "would work unedited". My closest analogue covers all body calls, not cross-section ones: 99.1% right in canon and 97.3% in commons. That is a different population, so it is a comparison, not a refutation.

**F2 (sinks). Recommend section inputs only now, and later a marker per input rather than making every input a sink.**

- **Deciding reason (corpus-3).** In commons, 51 of the 73 silent misfills fall on inputs that are both short-named and of primitive type, nearly all of them helper parameters.
- **Why a marker.** A marker the author must write keeps those helpers out, and still admits `d : Deceased person`.

**F3 (matching). Recommend: match by name, and treat a type mismatch as an error, never as a reason to look further out.**

- **Deciding reason.** No corpus rule input has a `TYPICALLY`, so today a skipped fill and a type error are both loud.
- **Where they differ.** Only when a farther same-named, same-typed name exists, which name-and-type matching would then use silently.
- **Not measured.** I did not count how often a nearer differently-typed name shadows a farther same-typed one; the 3 + 6 `MAYBE`/`LIST` lifts are where it would bite.

**F4 (unread inputs). Recommend "dropped from the elaborated signature if not read after filling".**

- **Deciding reason (corpus-2).** "Demanded" gives 26–30% of rules an input they never read, and makes placeholder values a silent hazard.
- **Cost.** §3.2's sentence retiring `R(f)` has to be rewritten.

**F5 (restatement). Recommend "the same input at the same type; an error at a different type".**

- **Deciding reason.** Adopting a section `GIVEN` over existing rules restates it in every rule that already declares it. For each file's most common input alone, that is 819 canon rules and 2,120 commons rules.
- **Why not an error.** An error would force deleting every one of those lines in the same edit.

**F6 (rules as values). Recommend the proposed default; the evidence is too thin to move it.**

- **Deciding reason.** Bare rule references number 23 in canon and 13 in the commons sample.

**F7 (scope beats `TYPICALLY`). No recommendation from the corpus.**

- **Deciding reason: the corpus cannot test the precedence.**
  - 38 of the 21,230 rule-input slots across all four corpora carry a `TYPICALLY` default, and all 38 are in `ok/` feature tests.
  - The word `TYPICALLY` appears in 3 canon files and 60 commons files, on record fields or in comments (for example canon `sg/child-support/sg-child-support-domain.l4:96`), never on a rule input in the files I extracted.
- **So** the choice should be made on the `TYPICALLY` spec's own grounds.

**F8 (named-only). Recommend against withdrawing positional calls; if F8 is adopted, keep them for one-input rules and mixfix templates.**

- **Deciding reason.** corpus-4's 8,766 canon sites have no named precedent.
- **Also.** F8 makes every helper input a sink, and corpus-3 found misfill rates of a third on short-named primitive helpers.

## 6. What I tried that the proposal survived

- **§5's shared-referent claim for inputs of declared types.** A fill would be wrong for 0.1% of such slots in canon (2 of 1,754) and 0.4% in commons (10 of 2,304).
- **§3.5's "binders fill by name".**
  - 153 of the 154 binders whose body calls a rule with a same-named input pass the binder itself. The exception is `subjects/nz/consumer-guarantees-act-1993/encodings/cga-goal.l4:47`, `g ← g's guarantee failed`.
  - So R2's "residual price" (`PROPS-REDTEAM-2026-09-03.md:307-309`) is paid nowhere in the corpus, and reopening R2 turns it into right fills.
  - 130 of the 154 binder names are one or two letters, and they still came out right, which is one more reason not to repair corpus-3 by name length alone.
- **`WHERE`/`LET` locals as sources.** 202 right fills and 0 wrong across canon and commons, with 7 commons slots of a type my walker could not read.
- **The binder-shadowing rename hazard of §5.** In canon, one pattern binder shadows an outer same-named name: `sg/succession/cleanroom/wills-act.l4:800`, `the date of execution`, shadowing an opened field. I did not check which value a fill there would take.
- **The proposal's own file counts** at its line 49: 5 under `legal/`, none in canon, 1 in commons. They hold by my grep, counting `legal/tests/imaginary-alcohol-act.l4`.
- **`@export` inflation.** There is none in canon (91 flagged, 91 in source).
- **Self-recursion.** It does not hang silently: the evaluator's step limit reports it (corpus-5).
- **Shrinking F4 by factoring only "real" subject inputs.** It does not work: the unread share is the same for inputs declared by at least five rules.
