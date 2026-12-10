---
name: encoding-a-subject
description: Encodes a whole body of law — an Act, a set of regulations, a fee schedule, a standard-form contract — into L4 from its source text, and deposits the result in legalese/canon. Covers the work around the L4 itself — gathering the sources, writing the brief, a coverage table so nothing is silently skipped, nouns before rules, tests taken from the source, claims about every input checked with `l4 prove`, a self-check that reads diagnostics rather than exit codes, an independent test pass, NOTES.md, and the canon layout. Use when the user asks to encode, formalise or translate an entire statute, regulation or contract into L4, to "do an encoding" of something for canon, or to write a brief for one. For L4 syntax and drafting idioms it hands off to `writing-l4-rules`.
---

# Encoding a body of law in L4

This skill is the workflow for producing a complete, reviewable L4 encoding of one body of law, and filing it in [`legalese/canon`](https://github.com/legalese/canon), the corpus repository.
It sits between two other things:

- **[`writing-l4-rules`](../writing-l4-rules/SKILL.md)** teaches the language: syntax, `IS` / `MEANS` / `IF`, regulative rules, dates, and the drafting idioms for statutory text (`references/drafting-patterns.md` and `references/source-patterns/` there).
  Everything in this skill that says "encode" means "encode the way that skill says".
- **The `go` pipeline** — Legalese's private repository `legalese/l4-pipeline`, run from `etc/go/` of an l4-ide checkout, with its own `running-the-l4-pipeline` skill — takes a _finished_ encoding and checks it, projects it to DMN, BPMN, a web wizard and so on, and writes a conversion report.
  It does not write L4.
  You do not need it to produce a good encoding, and nothing in this skill depends on it.

## What makes the difference

Measured on 2026-09-21 on an Israeli licensing Law and its fee regulations (the THERMOSTAT comparison): **one agent working alone from a good brief produced encodings as faithful as a pipeline of thirteen or fourteen agents, at about a tenth of the cost** — $15–21 against about $172.
The pipeline's extra stages bought no correct answer the single agent missed.
The one stage that earned its keep was an **independent test author**, who wrote expectations from the sources before reading the encoding, and flagged the one reading the comparison scored as a departure from the source.

So the default this skill teaches is: **one session, a brief that pins everything, the strongest model you have at high effort, and an independent test pass at the end.**
Most of the quality comes from the brief.

## The workflow

### 0. Before you start

- **Know the target, and do not confuse it with the binary.** The brief names the target compiler, `main` or `unstable`: the one that has to read the deposit. The `l4` you run is a different question. Commons wants encodings a `main` build can read, so the target is `main` unless the brief says `unstable`, and running an `unstable` binary does not license `unstable` syntax. Write inside what `writing-l4-rules/references/dialects.md` says `main` reads (the claims module of step 6a, deliverable 5 of the brief, is the one exception: it is read by `unstable` only; decided by Claude 2026-12-02, pending Meng's review), and let `check.sh` (step 7) confirm it with a main build.
- **Get a current `l4`.** Install it with this plugin's `scripts/install-l4.sh`, which fetches the release it was built against and checks its digest, or download an archive from [`legalese/prereleases`](https://github.com/legalese/prereleases/releases) — each carries a `BUILD-INFO.txt` naming the commit it was built from.
  `l4 --version` prints the build, as a release line or as `dev` for a build from a working tree; the `BUILD-INFO.txt` of an archive is the record for a binary old enough not to answer it (the flag landed on `unstable` on 2026-10-14 and on `main` the next day).
  The authoring skill documents the language as it is on `unstable`; **a binary older than the skill rejects constructs the skill tells you exist**, and the symptom is a parse error that reads like your mistake.
  Measured: `@lang en`, a spelling of the `@lang` declaration the authoring skill documents, is a parse error at line 1 on the 7 September 2026 prerelease.
  Note that `install-l4.sh` links `~/.local/bin/l4`, replacing whatever was there.
- **Leave `JL4_LIBRARY_PATH` unset.** The standard library is compiled into the binary and always matches it; pointing the variable at a newer library produces a cascade of `could not find a definition` errors.
- **Use the strongest model available, at high effort.** The comparison above ran every arm on Opus at high effort.
- **Clone `legalese/canon`**, or fork it if you are not in the Legalese GitHub organisation (step 10).

### 1. Gather the sources, with provenance

Put every source file in one `inputs/` directory and record, for each: where it came from (URL), when you fetched it, its sha256, and whether it is **authoritative** or an **aid** (an unofficial consolidation, a translation, a commentary).

- **Fetch the instrument it is made under, too.** A regulation is made under an Act; a statutory instrument under a parent Act.
  You cannot tell whether a word in the subject is compelled or chosen without reading the text above it.
  The worked case: SEC Regulation Crowdfunding computes an investment limit from "the greater of" income or net worth; the statute it implements says only "income or net worth … as applicable", and the SEC chose "lesser of" in 2015 and reversed itself in 2021.
  Read alone, "greater of" looks like a command. It is a reversible policy choice.
- **Look for the versions that matter.** A draft and the text as made; the text before and after an amendment. Each is a **vintage**, and each is in scope as its own answer.
- **Record the in-force date** the text is stated at — the consolidation banner, or the gazette date.
- **Quote from the fetched text, mechanically.** Every string you later put in the encoding should be copied from these files, never reconstructed from memory.

### 2. Write the brief

Copy [`assets/brief-template.md`](assets/brief-template.md) and fill in every ⟨…⟩.
[`references/example-brief.md`](references/example-brief.md) is a real one, the brief behind the comparison above.

The brief pins **scope** (which provisions, by number), **deliverables**, and **the rules that matter**.
Write it even when you are the encoder: it is what a reviewer reads to learn what you were trying to do, and what the independent test author in step 8 works from.
If you find yourself wanting to tell the encoder something that is not in the brief, put it in the brief.
The brief names the **target compiler** (default `main`, from build 98).
The encoder reads that line, and reads [`writing-l4-rules/references/dialects.md`](../writing-l4-rules/references/dialects.md) before writing when it says `main`.

### 3. Enumerate before you encode

Before writing a line of L4, list **every provision in scope** in a coverage table in `NOTES.md`: its number as the source writes it, its heading, and a disposition — `encoded`, `inert` (quoted but not operative, e.g. a purpose clause), `out-of-scope` (with a reason of real length), or `deferred`.
Everything starts `deferred`; move each row as you land it.

**Why this is not bookkeeping:** `l4 check` proves a module is valid L4. A module that encodes Chapter 1 and stops passes exactly as cleanly as one that encodes the whole Act, and so does every test you wrote for Chapter 1.
Under-coverage is the one large defect nothing else detects. The table is the detector, and an encoding with rows still `deferred` says so out loud.

### 4. Nouns first: one shared domain module

Read the whole source, then write **one module of nouns only**: the entities, their fields, the enumerations — `DECLARE` and nothing else. No rules, no `#EVAL`.
Every other module imports it.

The membership test: **could a witness of ordinary competence testify to this fact, or does answering it require reading the Act?** Only the first kind belongs here.
"The will was signed at the foot or end" is a fact a witness can testify to; whether that makes the will valid is a rule, and belongs with the section that says so.

A list the source uses in two places (the harm intended and the harm caused) is one type here, with one `BOOLEAN` field for each alternative.

Doing this first matters because two chapters written separately will each invent their own record for the same person or thing, and the difference only surfaces when the modules have to compose — by which time one of them gets rewritten.

### 5. Encode the rules against those nouns

Now encode, a section or a unit at a time, moving each coverage row as you go.
How to write each construct is [`writing-l4-rules`](../writing-l4-rules/SKILL.md)'s job; read its `references/drafting-patterns.md` and the `references/source-patterns/` pages before you start, not when you get stuck.
The rules that decide whether a reviewer can trust the result:

- **Isomorphic.** Someone holding the source beside your module can check it provision by provision.
  One source provision → one recognisable place in the L4, with the source's numbering and an `@ref` citation on every rule.
  If you keep the source as a text file, quote it and put source locators on the `@ref`, so that a script can check the quotation and the citation against the file: [`references/source-locators.md`](references/source-locators.md).
  In inert style, field opening lets an operative atom read as the source's own words (`building`, not `f's building`) (target `unstable`). It is experimental: a `main` target keeps the `f's`, whatever `l4` you run (`main` rejects it, `writing-l4-rules`' `references/dialects.md`, probe 41); see "Field opening" in `writing-l4-rules`' `references/drafting-patterns.md`.
- **One leaf for each alternative the source lists**, including a list inside one phrase ("threatening, abusive or insulting words or behaviour"), in inert style, with the facts in a record so that a leaf reads as a path (`accused's intent's alarm`).
  This is the resolution to encode at.
  The splitting, the record and the path reading were asked for by Meng 2026-12-04; what this skill, the brief template and the reviewer's lens say about shared types, tests and forks is decided by Claude 2026-12-04, pending Meng's review.
  How to do it, and what it changes, is "Split every list inside a phrase" in `writing-l4-rules`' `references/drafting-patterns.md`; it reads on `main` as well as `unstable`.
  A name that still contains " or " needs a reason: the source defines the span, or it is a doublet that names one thing.
- **Vintages are inputs, never merged.** Where the law exists in two versions, use the rule-version (rule-effective-time) mechanism in `writing-l4-rules` (`references/source-patterns/04-dates-and-periods.md`), or take the vintage as an explicit input. A vintage that is silent on something answers with silence — never with a number borrowed from another vintage.
- **`REFUSE "…"` where the sources do not answer** (target `unstable`) — never `FALSE`, `0` or a plausible default.
  By a run on 2026-11-27, `main` builds 98, 99, 102 and 108 have no `REFUSE`, and builds 109 and 112 read it.
  By source (`git grep` at the `l4-ide-build-N` tags of the `l4-ide` repository), `REFUSE` is absent at builds 100, 104 and 107 and present at build 110.
  A `main` encoding that must run on a build before 109 returns `NOTHING` from a `MAYBE` instead, as `dialects.md` says; the default `main` target, build 98 or later, is such an encoding.
  `check.sh` compares with the newest `main` build, which reads `REFUSE`, so it will not catch one: run it with `L4_MAIN_BUILD=98` as well, and no `L4_MAIN`.
  `MAYBE` / `NOTHING` where the source itself names an absent case.
  See `references/source-patterns/11-when-the-encoding-cannot-answer.md`.
  Do not invent your own three-valued logic (`Established` / `Rejected` / `Unresolved` enums threaded through every rule): the language already has these, and a home-made version is one more thing a reviewer must learn before they can read a single rule.
- **Inputs as `GIVEN`**, threading a record where there are many facts. `ASSUME` is deprecated for inputs.
- **`BRANCH IF … IF … OTHERWISE`, not chains of `ELSE IF`.**
- **Several modules, not one.** A 2,000-line single file cannot be reviewed section by section. Split along the source's own structure: the domain module, then one module per Part or topic, then the tests.
- **Another law's encoding is copied in, never referenced.**
  When a provision depends on another law that has its own encoding (an Interpretation Act's rules for counting time are the usual case), copy that encoding's module into your encoding folder and `IMPORT` it by name.
  Do not reach into the other encoding's folder, by a relative path or through `JL4_LIBRARY_PATH`: it is a different bundle, maintained on its own schedule, so when it changes your answers change with it, unreviewed, and when it moves your encoding stops loading.
  The reviewer who asked for this put it as "Copy dependencies, don't live reference them if they belong to a different bundle" (serrynaimo, 2026-11-05); it is how `npm` treats a package, and why a deployment packs the libraries it uses.
  The rules for the copy:
  - **Byte for byte.** Never edit a copied module, not even to add a comment, so that anyone can check it against its source with one `diff`. If it needs a fix, fix it in its own encoding first, then copy it again.
  - **Its imports come too.** Copy every module it imports, other than the libraries that ship with `l4` (`prelude`, `daydate` and the rest).
  - **It must check under your target.** A module written for `unstable` (one that uses a section `GIVEN` or `SET OF`, say) will not load in an encoding for `main`, and one that uses `REFUSE` loads on `main` builds 109 and 112 and not on builds 98, 99, 102 or 108 (by a run on 2026-11-27). Then do not copy it: take its effect as a named input, and say so in the fork register.
  - **If it does not answer your question, do not bend it.** Write what you need in your own module, and say in the fork register why the copy was not enough.
  - **Record where it came from** in `NOTES.md` (step 9): the source folder, the commit you copied it at, and its `sha256`. List it in `encoding.json`'s `modules` like any other module.
  - **Refresh it on purpose.** A newer version of the source is not picked up by itself. Copying it again is a change to your encoding: re-run `check.sh`, and record the new commit and `sha256` in `NOTES.md`.

### 6. Tests: from the source, never from the code

Write a tests module whose expected values come **from the source**: worked examples the source or the regulator prints, scenarios on both sides of every threshold and every date edge, one per route through each schedule, and — for a law with vintages — the same scenario asserted against each vintage.

- **Each leaf is tested for the difference it makes.** In an "or" list, each member alone gives yes and none gives no; in an "and" list, all give yes and each one missing gives no; the answers swap under a negation. Where two lists share a type, keep the member of the same name false in the other list. The full recipe is in "Split every list inside a phrase".
- **A failing assertion is a finding.** Never edit an expected value until it matches what the code computed. If the source and the encoding disagree, one of them is wrong, and which one is the interesting question.
- **Some tests are meant to fail.** When you transcribe a table of expectations that the law as enacted does not meet (a draft's test cases run against the final text), keep those in their own file, say how many are expected to fail, and count them. That file doubles as proof your harness can fail.
- Test count is not a quality measure. In the comparison above, assertion counts ran from 149 to 871, and the encoding with the most was the one that departed from the source.

### 6a. Properties over every input

Step 6 checks the inputs somebody thought of.
For every provision that computes a number or a threshold-driven result, also write **claims about every input**, in a module of their own beside the tests, and check them with `l4 prove`.
A suite of concrete cases can run to thousands and still say nothing about the input nobody tried.
One 2026 encoding of a tax credit and its official form had 2,068 assertions, every one a concrete case, and no claim about every input existed until one was written afterwards; when it was, comparing the form with the statute over every input was where the tools mattered.

For each such provision, write:

1. **Bounds.** For example, never below zero, never above the amount before any reduction.
2. **Direction.** More of an input never raises the result, or never lowers it, where the text implies that.
3. **The step bound.** The largest change one unit of an input can cause.
4. **The exact change at each threshold the text names.** "For each $1,000 or fraction thereof" makes the first unit over the threshold cost a whole step: state that as an equation, with the size of the step.
5. **The form against the statute.** Where an official form, worksheet or calculator implements the same rule and is also encoded, compare the two over every input, in both directions: the form gives at least what the statute gives, and the form gives at most what the statute gives.
   A failure is a finding.
   Record it with its counterexample, and leave both encodings as they are (step 6: a failing assertion is a finding).

How to write them:

- **Free inputs.** Put the claims in `<name>-properties.l4`, beside the modules it imports, under a `§` section with its own `GIVEN`: that makes the section's inputs free, so an `#ASSERT` inside is a claim about every input.
  The `GIVEN` must be in the claims module itself; an assertion that reads a section `GIVEN` declared in an imported file is `unknown`.
  The suffix `-properties.l4` is reserved for claims modules, because `check.sh` sends every file that ends in it to `l4 prove` (decided by Claude 2026-12-02, pending Meng's review; `references/properties.md` says what that collides with).
- **State each premise, and say why.** A claim that needs one is written `premise IMPLIES claim`, with a comment saying why it is needed: that a count is not below zero, or is a whole number, or that there is at least one.
  A claim that needs no premise is better, and a premise you do not need makes the claim say less.
- **Pair a weak claim with a sharp one.** A bound that a rule returning 0 would satisfy is weak; an exact value at a threshold is sharp.
  Write both, and say in `NOTES.md` which is which.
- **Read every verdict, as step 7 reads diagnostics.** `proved` holds at every input.
  `refuted` comes with a counterexample, which `l4 prove` has replayed in the evaluator: it is a missing premise or a defect in the rule, and which one is a decision for you.
  `unknown` is a timeout or an input the prover cannot reason about, and it is **not a pass**: record it.
  Dates, `MAYBE` values, text, lists and some built-ins are refused today, so write the claim over the date-free parts, and say in `NOTES.md` what was fixed to do so.
- **Run it.** `l4 prove` needs z3 (on `PATH`, or `Z3_EXE`) and an `unstable` `l4`; `main` builds 98 and 112 have no `prove` command (measured 2026-12-02; build 110 was not run) and `main` rejects a section `GIVEN`, so a claims module is read by `unstable` only, whatever the target (decided by Claude 2026-12-02, pending Meng's review: a deposit whose target is `main` may carry a module that `main` cannot read; whether `encoding.json`'s `modules` lists it is not decided, see `references/canon-deposit.md`).
  `check.sh` does not run a `*-properties.l4` module with `l4 run` or on `main`; it runs `l4 prove` and prints how many claims were proved, refuted and unknown.
  **A claims module holds claims only (decided by Claude 2026-12-02, pending Meng's review):** every directive in it must be an `#ASSERT` that `l4 prove` sends to the solver.
  A concrete `#ASSERT` (which `l4 prove` decides by evaluation and does not prove), an `#ASSERT REFUSED` (which it never attempts), and any `#EVAL`, `#EVALTRACE`, `#TRACE` or `#CHECK` make the row red, whatever else it says, so they go in the tests module.
  Measured with `#EVAL 1 DIVIDED BY 0` in a claims module: `l4 prove` does not run it and prints no error for it, so the row would have been green.
  `check.sh` counts directive tokens in the text, so one written inside a block comment, a `//` comment, a string or a backtick name also turns the row red, and its message says it may be a false red.
  The row is also red unless the number of claims not proved equals the count `expected_open` gives for that module, more or fewer: a claim that is now proved turns it red until the count is lowered.
  That count says how many may stay open and cannot say which: a finding that is fixed while a different claim breaks leaves it unchanged and the row green, so read the lines under the row against `NOTES.md`.
  A run in which `l4 prove` could not run, or sent no claim to the solver, is a red row with its cause: a loud failure.
  A `--` that is not a comment (inside a block comment, a string, a backtick name, an inline `<<...>>` or a `[...]`) hides a later directive on its line from that count.
  Measured on 2026-12-02: where a `;` and a directive follow it on the line, the row is red, with its own cause or as a parse error; and a directive in the middle of a line with no `;` is a parse error that `l4 prove` reports.
  That no other shape hides a directive is argued from the lexer source, not proven.
  The failure that still prints nothing, measured, is a swap that leaves the `expected_open` count unchanged.
  `check.sh` passes no argument to `l4 prove` by default; `L4_PROVE_ARGS="--timeout 60"` raises the 10 seconds a solver gets for each claim.
  A verdict can depend on machine speed and on whether cvc5 is installed, so a count of `unknown` can differ between two machines: write the build, the z3 version and the arguments into `NOTES.md` with the count (decided by Claude 2026-12-02, pending Meng's review).
- **Write it into `NOTES.md`** (step 9), with the verdict lines copied from `l4 prove`.

[`references/properties.md`](references/properties.md) has a worked example in L4, an allowance with a threshold, a step and a floor at zero, with its real `l4 prove` output, the other verdicts, and the form-against-statute comparison.

### 7. The self-check loop — read the diagnostics

**Read the diagnostics, not only the exit code.**
`l4 run` exits 1 when an `#ASSERT` fails, but it exits 0 when one refuses, an `l4` built before legalese/l4-ide#518 exits 0 when one fails too, and no exit code says which assertion failed or how many ran.
The outcome is printed in one of three shapes, and only the first is on the `Message:` line itself:

- `Message:  assertion failed`, at `DiagnosticSeverity_Error`;
- `Message:`, then on the next line `assertion failed: expected a refusal, but the expression produced a value`, also at Error, from an `#ASSERT REFUSED` whose expression answered;
- `Message:`, then on the next line `assertion refused: …`, at **Warning**, from an `#ASSERT` whose expression refused. It is never an error, so a check that counts errors passes it.

Copy [`assets/check.sh`](assets/check.sh) into the encoding directory. It runs every module and prints, per module, errors, assertions satisfied, failed and refused, reading the line after every `Message:` so that all three shapes are counted. It exits non-zero on any error that is not an expected failed assertion, on any refused assertion, and when a module's failures differ from the count its `expected_failed` table gives (zero, unless you list a module that is meant to fail):

```bash
L4=/path/to/l4 ./check.sh
```

Run it after every unit you land. Report the numbers it prints, never "it's green".
A module named `*-properties.l4` (step 6a) is the exception, here and in the target check below: `check.sh` checks it with `l4 prove` and prints a row of proved, refuted and unknown claims.
The row is red when the number of claims not proved differs from the count `expected_open` gives for that module, more or fewer (a count cannot tell which claim it is: read the lines under the row against `NOTES.md`).
It is also red when the module holds a directive that is not a claim, which a claims module must not (decided by Claude 2026-12-02, pending Meng's review).
An `unknown` is never a pass.

**It also makes the target check.**
Unless you set `L4_TARGET=unstable`, `check.sh` runs every module with a main build as well as with your `l4`, and compares the four counts.
Copy [`assets/fetch-main-l4.sh`](assets/fetch-main-l4.sh) beside it: `check.sh` calls that to get the newest main build, and caches it.
`main` 1.6.112 reads `REFUSE`, `@lang` and `YMD`, which build 98 does not, so a check against the newest build does not hold an encoding to the default minimum, build 98: run `check.sh` with `L4_MAIN_BUILD=98` as well, and no `L4_MAIN`.
A line that ends `reads differently on main` is a module `main` cannot read as it stands; `writing-l4-rules/references/dialects.md` says what to write instead.
Every module is run twice, once with each build, with your environment (a module that fetches over the network or reads `ENV` does that twice), and the comparison is of counts, not of which assertion fails; the header of `check.sh` says what to do about both.
Exit status 2 means the main step did not run (no main build for your platform, no network, no `fetch-main-l4.sh`), and that is not a pass.
A module `main` does not finish within `L4_MAIN_TIMEOUT` seconds (300 unless you set it) is red as well: `main` is the compiler that has to read it, and some modules that run in a second on `unstable` take minutes on `main`.
The check counts error diagnostics and assertion lines and nothing else.
It sees a module `main` rejects, and a difference that changes an `#ASSERT`'s outcome.
It does not see a different `#TRACE` outcome, because a trace prints no assertion line: for the rows `dialects.md` marks as degrading, run the file with both builds and compare the traces yourself.

### 8. The independent test pass (recommended)

Start a **fresh session** — one that has not seen your encoding — give it the brief and the sources, and have it decide what the answers should be **before** it opens the encoding. Only then does it read the encoding for names and write `tests-independent.l4` asserting those answers.
Every assertion it leaves failing is a disagreement between two readings of the source, and each one is worth your time.
Prompts for this, and for an optional adversarial reviewer, are in [`references/second-pass.md`](references/second-pass.md).

### 9. Write NOTES.md

A reviewer reads this first. It carries:

1. **What is encoded and what is not**, in a paragraph — the scope, stated as provisions.
2. **The coverage table** from step 3, with no row left `deferred` (or with the reason if some are).
3. **The fork register**: every ambiguity you met — the readings you saw, the one you took, and why, with the text that licenses each reading.[^judgment-calls]
   A fork resolved by a court or the regulator says who settled it. "No ambiguities found" is a claim a reviewer will not believe; if you found none, say where you looked.
   Splitting a list opens forks that a long name hides: whether a list used twice must match (the harm caused being one of those intended), whether separate lists may be satisfied by different acts, and whether a noun is implied by its qualities. Register each.
4. **An answer table** where the subject has one — the fee for each service in each vintage, the threshold for each grade — with the provision cited per cell.
5. **What `check.sh` prints**, main columns included, and the main build it compared with, and which failing assertions are expected, and why.
   Also the **target** the encoding was written for, `main` or `unstable`.
6. **Open questions** for a domain expert.
7. **Copied modules**, if any (step 5): for each module copied from another encoding, the folder it came from, the commit it was copied at, and its `sha256`.
8. **Claims about every input**, for every provision that computes a number or a threshold-driven result (step 6a): the `l4` build and the z3 version, one verdict line for each claim (`proved`, `refuted` with its counterexample, `unknown` with its reason), what the encoder did about each one not proved, which claims are weak and which sharp, and, for an input the prover refuses, what was fixed to write the claim without it.
   Any difference between an official form and the statute is listed with the other findings, unfixed.

[^judgment-calls]:
    Why every reading, and not only the one taken: an ambiguity is a judgment call, and people working with an agent tend to take the reading it argues for.
    In a randomised study, 50 analysts doing a causal-inference task with Claude Code went with the agent's lean on 86% of four such choices, where about 50% would mean the lean made no difference; 77% later repeated the agent's arguments, and 15% credited it (Herdağdelen, Joren and Tamkin, ["How AI agents shape experts' judgment calls"](https://www.anthropic.com/research/agents-judgment-calls), Anthropic, 27 October 2026).
    The authors note that such deferral is hard to catch, because "the work can look sound whichever option is chosen", and suggest that agents make the best case for each option.
    The study is of one statistics task, with one model and leans the authors strengthened on purpose, not of law; the register is where a reviewer can see the reading you did not take, and choose it.

### 10. Deposit it in canon

[`references/canon-deposit.md`](references/canon-deposit.md) has the layout, the two descriptor files, and the commands.
In short: members of the Legalese GitHub organisation commit to `main`; anyone else is welcome through a fork and a pull request. `subjects/<jurisdiction>/<slug>/` for the law, and `encodings/<row>/` for your encoding of it.

### 11. Hand it over

Mark the encoding `draft` in `encoding.json` and say, in its `not_reviewed` note, that no domain expert has read it against the source yet.
The review that turns `draft` into `reviewed` is a human who knows the law reading the modules section by section against the source — the pipeline calls it HG1 — and nothing automated substitutes for it.

## The failures seen most often

Each of these is a way for an encoding to look finished and not be:

| failure                                                          | what prevents it                                         |
| ---------------------------------------------------------------- | -------------------------------------------------------- |
| a fifth of the Act encoded, every check green                    | the coverage table (step 3)                              |
| the same person declared three ways in three chapters            | nouns first (step 4)                                     |
| one 2,000-line module nobody can review against the source       | split along the source's structure (step 5)              |
| a home-made `Unresolved` value instead of `REFUSE` / `MAYBE`     | step 5, and `writing-l4-rules`' page 11                  |
| a number from the amended text answering for the original        | vintages as inputs (step 5)                              |
| a list of alternatives hidden inside one name                    | one leaf for each alternative (step 5)                   |
| tests that restate the code, so they cannot fail                 | tests from the source; the independent pass (steps 6, 8) |
| thousands of concrete cases and no claim about every input       | claims checked with `l4 prove` (step 6a)                 |
| an expected value edited until the test passed                   | a failing assertion is a finding (step 6)                |
| "all green" over a run with failed or refused assertions         | `check.sh`, not the exit code (step 7)                   |
| valid-looking syntax rejected by an old binary                   | a current `l4` (step 0)                                  |
| an encoding only an `unstable` binary can read, filed for `main` | the target check in `check.sh` (step 7)                  |
