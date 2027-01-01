---
name: encoding-a-subject
description: Encodes a whole body of law — an Act, a set of regulations, a fee schedule, a standard-form contract — into L4 from its source text, and deposits the result in legalese/commons. Covers the work around the L4 itself — gathering the sources, writing the brief, a coverage table so nothing is silently skipped, nouns before rules, tests taken from the source, a self-check that reads diagnostics rather than exit codes, an independent test pass, NOTES.md, and the Commons layout. Use when the user asks to encode, formalise or translate an entire statute, regulation or contract into L4, to "do an encoding" of something for Commons, or to write a brief for one. For L4 syntax and drafting idioms it hands off to `writing-l4-rules`.
---

# Encoding a body of law in L4

This skill is the workflow for producing a complete, reviewable L4 encoding of one body of law, and filing it in [`legalese/commons`](https://github.com/legalese/commons), the corpus repository.
It sits between two other things:

- **[`writing-l4-rules`](../writing-l4-rules/SKILL.md)** teaches the language: syntax, `IS` / `MEANS` / `IF`, regulative rules, dates, and the drafting idioms for statutory text (`references/drafting-patterns.md` and `references/source-patterns/` there).
  Everything in this skill that says "encode" means "encode the way that skill says".
- **The `go` pipeline** — a separate tool of Legalese's, not part of this plugin and not published, run from `etc/go/` of an l4-ide checkout by people who have it — takes a _finished_ encoding and checks it, projects it to DMN, BPMN, a web wizard and so on, and writes a conversion report.
  It does not write L4.
  You do not need it to produce a good encoding, and nothing in this skill depends on it.

A copy of this skill is also kept in `legalese/commons`, at `.claude/skills/encoding-a-subject/`, and on 29 December 2026 the two differ.
Only this copy has step 2a ("Read for trouble first"), the extra things a brief must get right (step 2), the finer coverage rows (step 3), several rules of step 5 (one rule for one duty, lasting duties, what the text takes for granted, where the text is silent), three kinds of test in step 6, the third session that settles disagreements (step 8), and `srcrefs.py` and `fetch-main-l4.sh` under `assets/`.
Only the Commons copy has the check against the build that Commons pins, `newest-unstable.sh`, the schemas, `tests/run-tests.sh` with its fixtures, `references/splitting-lists.md`, the split of an encoding into law modules and one seat file for each seat (step 5), and the rule that every change to Commons goes through a pull request (step 10, where this copy says that members commit straight to `main`).
Each copy has its own `check.sh`, and the two check different things.
For an encoding that goes into Commons, the encoding guide decides where a copy disagrees with it.

## What makes the difference

Measured on 2026-09-21 on an Israeli licensing Law and its fee regulations (the THERMOSTAT comparison): **one agent working alone from a good brief produced encodings as faithful as a pipeline of thirteen or fourteen agents, at about a tenth of the cost** — $15–21 against about $172.
The pipeline's extra stages bought no correct answer the single agent missed.
The one stage that earned its keep was an **independent test author**, who wrote expectations from the sources before reading the encoding, and flagged the one reading the comparison scored as a departure from the source.

So the default this skill teaches is: **one session, a brief that pins everything, the strongest model you have at high effort, and at the end an independent test pass whose disagreements a third session settles.**
Most of the quality comes from the brief.

## Whose seat

An encoding answers the questions that a person asks about the law that applies to them, and that person's position is a **seat**.
There is always the seat of the individual the law is applied to (the tenant, under a tenancy law), and there may be others beside it, for other parties the law puts duties on (the landlord).
So a request to encode an Act "from the seat of the landlord" asks for that seat, and the tenant's is still required.
Settle the seats before you write the brief, and name them there.
Which seats a law needs, how their questions are put and where to record them are in the commons encoding guide, under [Whose seat](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#2-whose-seat); for the seat files, and for bringing an older encoding up to date, read [Law modules and seat files](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#3-law-modules-and-seat-files).
Before a seat's questions are published, read [Before a question is published](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#before-a-question-is-published): a question can mislead people although every test holds.

## The workflow

### 0. Before you start

- **Know the target, and do not confuse it with the binary.** The brief names the target compiler, `main` or `unstable`: the one that has to read the deposit. The `l4` you run is a different question. Commons wants encodings a `main` build can read, so the target is `main` unless the brief says `unstable`, and running an `unstable` binary does not license `unstable` syntax. Write inside what `writing-l4-rules/references/dialects.md` says `main` reads, and let `check.sh` (step 7) confirm it with a main build.
- **Get a current `l4`.** Install it with this plugin's `scripts/install-l4.sh`, which fetches the release it was built against and checks its digest, or download an archive from [`legalese/prereleases`](https://github.com/legalese/prereleases/releases) — each carries a `BUILD-INFO.txt` naming the commit it was built from.
  `l4 --version` prints the build, as a release line or as `dev` for a build from a working tree; the `BUILD-INFO.txt` of an archive is the record for a binary old enough not to answer it (the flag landed on `unstable` on 2026-10-14 and on `main` the next day).
  `check.sh` (step 7) copies that line into `encoding.json`, so write with a prerelease or `main` build: a build that says `dev` gets no row of its own there.
  The authoring skill documents the language as it is on `unstable`; **a binary older than the skill rejects constructs the skill tells you exist**, and the symptom is a parse error that reads like your mistake.
  Measured: `@lang en`, a spelling of the `@lang` declaration the authoring skill documents, is a parse error at line 1 on the 7 September 2026 prerelease.
  Note that `install-l4.sh` links `~/.local/bin/l4`, replacing whatever was there.
- **Leave `JL4_LIBRARY_PATH` unset.** The standard library is compiled into the binary and always matches it; pointing the variable at a newer library produces a cascade of `could not find a definition` errors.
- **Use the strongest model available, at high effort.** The comparison above ran every arm on Opus at high effort.
- **Clone `legalese/commons`**, or fork it if you are not in the Legalese GitHub organisation (step 10), and read its [encoding guide](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md).

### 1. Gather the sources, with provenance

Put every source file in one `inputs/` directory and record, for each: where it came from (URL), when you fetched it, its sha256, and whether it is **authoritative** or an **aid** (an unofficial consolidation, a translation, a commentary).

- **Fetch the instrument it is made under, too.** A regulation is made under an Act; a statutory instrument under a parent Act.
  You cannot tell whether a word in the subject is compelled or chosen without reading the text above it.
  The worked case: SEC Regulation Crowdfunding computes an investment limit from "the greater of" income or net worth; the statute it implements says only "income or net worth … as applicable", and the SEC chose "lesser of" in 2015 and reversed itself in 2021.
  Read alone, "greater of" looks like a command. It is a reversible policy choice.
- **Look for the versions that matter.** A draft and the text as made; the text before and after an amendment. Each is a **vintage**, and each is in scope as its own answer.
- **Record the in-force date** the text is stated at — the consolidation banner, or the gazette date.
- **Quote from the fetched text, mechanically.** Every string you later put in the encoding should be copied from these files, never reconstructed from memory.
- **Link to the source and leave its text out.** `inputs/` is your working directory, and you keep your copy of the text outside the Commons repository.
  For a new encoding, the subject's `registers/source-bundle/` holds a record of each source and not its text; texts already stored in Commons stay.
  The guide's [Sources](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#8-sources) section says what goes with the record, how to fetch, and what the licences allow.

### 2. Write the brief

Copy [`assets/brief-template.md`](assets/brief-template.md) and fill in every ⟨…⟩.
[`references/example-brief.md`](references/example-brief.md) is a real one, the brief behind the comparison above.

The brief pins **scope** (which provisions, by number), **deliverables**, and **the rules that matter**.
Write it even when you are the encoder: it is what a reviewer reads to learn what you were trying to do, and what the independent test author in step 8 works from.
If you find yourself wanting to tell the encoder something that is not in the brief, put it in the brief.
The brief names the **target compiler** (default `main`, from build 98).
The encoder reads that line, and reads [`writing-l4-rules/references/dialects.md`](../writing-l4-rules/references/dialects.md) before writing when it says `main`.

Three more things a brief must get right:

- **Do not let a score set the grain.**
  A brief that scores regenerated text sentence by sentence against the source, or counts each sentence not printed from a rule as a cost, rewards rules cut at full stops and rules written only so that a sentence prints: a thing as `PARTY`, a deeming written as a `MUST`, a number passed in only to be printed.
  Say in the brief that the unit is the duty (step 5), that a sentence the encoding cannot print is a finding and not a reason to add a rule, and that the encoder never trades the logic for the text.
- **Name the language entries the encoder must read.**
  An encoder told to extend an earlier encoding learns from its files, its wrong choices included, and may never open `writing-l4-rules`.
  List the `references/source-patterns/` entries the subject will need (for a contract at least 5.2, the three questions of a duty; 5.5, "is not required to"; 5.12, "is due"; 7.1, deeming), and say which of the earlier encoding's choices are open forks rather than precedents.
  In December 2026 three encoders that extended an earlier encoding of one contract opened no page of `writing-l4-rules`, and the earlier encoding's choice to make things into parties spread to the whole contract; the wording is decided by Claude 2026-12-17, pending Meng's review.
- **Case files are part of the brief.**
  A key in a case file becomes an input's name, so write each key in the words of the question that uses it: a key `rent_paid_up_to` that holds the date the rent was paid reads the other way.

### 2a. Read for trouble first

Before you write any L4, read the whole source once for one purpose only: places where the text, taken at its word, disagrees with itself, or leads somewhere that the people it binds would not expect.
Encoding includes a reading anyway; this makes that reading look for trouble while your eye is still on the words and not on the types.

- **Try to dissolve each one before you write it down:** look for the definition, proviso, exception or other provision that removes it. If one does, drop it.
- **Write the rest to `ODDITIES.md`,** the most striking first, one entry each: a plain sentence that somebody who has never read the source would understand, the provisions (and the vintage, if there are several), the exact words, how it follows, a concrete case, and the best ordinary reading that would remove it.
- **Then leave those entries as they are.** What you learn later goes beside them, so that a reviewer can tell what the reading saw from what the encoding showed.

**Go back to the list when the encoding runs** (after step 7):

- For each entry, write what the rules do with its case: `shown by a run` (name the assertion), `dissolved by the rules` (say by which provision), or `not something the rules can show`.
- Add what the encoding itself brought out, with what brought it out: a case with no answer, an input that one of two sister rules reads and the other does not, two routes to one result that disagree on the day between them.

`ODDITIES.md` holds what is odd in the source; the fork register (step 9) holds every choice of reading and every silence, odd or not.
An oddity that is either goes in both, each pointing to the other.
Where two readings answer the same facts differently, write each as a rule named for its reading, so that people can point at the line they disagree about; the exported questions use the one that the register says you took.
A silence gets no rule.

Never bend a rule to remove an oddity, or to produce one.
If going back shows that you misread the source, mend the rule and say so beside the entry.
After any change, run `check.sh` again.

An entry is a lead and not a verdict: nobody who knows the subject has looked at it, the text may have been amended since, and what seems odd may have been intended. Say so at the top of the file.

**What this rests on:** on 24 December 2026, ten encoders (Opus, one for each of ten short Singapore statutes) were given an earlier form of this step, with at most ten entries in each of the two lists.
A published Lean project had reported 17 oddities in those statutes.
The encoders caught 12 of the 17, exactly the mark set beforehand, and all ten encodings ran with no error and no failed assertion; nobody compared the encodings with the statutes.
All 12 came from the first reading.
The second look added 99 entries, none of them among the 17. Nine of the ten second lists were full, and at least 14 of the entries were marked as already seen in the reading. Nobody has checked these, or the other entries of the first lists.
Two AI readers who only read, under other instructions and often with several statutes in one text, had caught 8 (Opus, a short brief) and 16 (Sonnet, a longer one) of the same 17, so encoding does not replace a separate reading where finding trouble is the main purpose.
It is a small test: one or two more or fewer could be chance, and it had no group of encoders who were not asked.

### 3. Enumerate before you encode

Before writing a line of L4, list **every provision in scope** in a coverage table in `NOTES.md`: its number as the source writes it, its heading, and a disposition — `encoded`, `inert` (quoted but not operative, e.g. a purpose clause), `out-of-scope` (with a reason of real length), or `deferred`.
Everything starts `deferred`; move each row as you land it.

**Why this is not bookkeeping:** `l4 check` proves a module is valid L4. A module that encodes Chapter 1 and stops passes exactly as cleanly as one that encodes the whole Act, and so does every test you wrote for Chapter 1.
Under-coverage is the one large defect nothing else detects. The table is the detector, and an encoding with rows still `deferred` says so out loud.

**A provision is too coarse a row.**
Under each provision, give every condition, exception, limit and time limit inside it a row of its own; a list of alternatives is one row.
Beside its disposition, each such row says:

- **read by**: the rule that reads it;
- **takes away or changes**: one item, one amount, or the whole right, duty or charge;
- **set off by**: whose act or state, and when;
- **must have caused it**: whether it must have caused the loss or the harm (yes, no, or the text does not say);
- **hangs on**: the rule whose result this one needs ("if the claim is accepted", "10% of", "in addition to").

Put a dash where a column does not fit; in a licensing Act or a tax most rows have a dash under the cause.
A van hire that keeps the deposit "for burns caused by smoking in the van" takes the cost of the burns and not the whole deposit, looks at who smoked during the hire, and has nothing to say about a flat tyre.
A surcharge of "10% of the tax payable" hangs on the tax: where no tax is payable there is no surcharge, however high the income.

A row that still has no rule when you finish is a decision to leave it out: list those rows in `NOTES.md` with a reason each.
"No fact for this" is a reason only with the name of the fact you looked for.
For a long Act keep the table in a file of its own, one table for each Part, and link it from `NOTES.md`.

**Why so fine:** in our own unpublished review of faults in finished encodings of contracts (December 2026), the largest group was a rule left out, a condition dropped, or a rule that reached the wrong thing, person or time.
For 11 of the 12 left-out rules and dropped conditions that were looked up, the encoder's own table already named the sentence.
So this step asks for a row for each condition; whether that lowers the number of faults has not been measured.

### 3a. List the limits before you write the rules

For each section, list every place where a person who read only that section, or only one sentence of it, would get a wrong or incomplete answer because other words change it.
This step calls each such place a limit; it does not mean a cap on a sum or on time.
The other words can be another section, another sentence of the same section, a note (the first day from which the section applies, or a law that is printed only there), or a definition, in another section or in an Act that defines words for every Act.
Make the list from the statute and all its notes, by somebody who has not seen the rules.
For each limit write a short story, a yes-or-no question, the answer of the section read alone, and the right answer: yes, no, "open" where the words can be read both ways, or "conflict" where the text gives two answers and no order between them.
Have two agents do it apart, and join the two lists.
That is more than this skill asks for elsewhere.
On Title 4 of the United States Code the joined list had 286 limits: the first list held 271 of them, the second 140, and 125 were on both.
When the rules exist, put every story to them as a test (step 6).
On Title 4 the list was made after the rules, and used to test and mend them; that it also helps to have it before the first rule is a judgment, not measured.
Where the list says that the text is open or contradicts itself, the rule asks the person or refuses, as step 5 says for a case the sources do not answer.
If you take one of the readings instead, enter the choice in the fork register (step 9) and tell the person that the answer rests on it.
A test of such a story expects that refusal, or one answer for each reading.
The list finds what tests miss: rules that had passed every test still answered 90 of the 286 stories wrongly.
It does not replace a reader who tries to break the rules: it held only 18 of the 41 faults that readers had reported on Title 4.
Keep the list beside `NOTES.md` and link it there.
The Title 4 row keeps its list as [`limits.csv`](https://github.com/legalese/commons/blob/main/subjects/us/title-4-united-states-code-flag-and-seal-seat-of-government-and-the-states/encodings/legalese-sonnet-5.6-title4/limits.csv) and describes it in [section 4 of its `NOTES.md`](https://github.com/legalese/commons/blob/main/subjects/us/title-4-united-states-code-flag-and-seal-seat-of-government-and-the-states/encodings/legalese-sonnet-5.6-title4/NOTES.md#4-the-list-of-limits).
Skip it only for a text without notes in which no provision changes the answer of another, such as one fee table; there a reader is enough (a judgment, not measured).

<!-- Evidence for step 3a, 29 December 2026.
One body of law (Title 4 of the United States Code, with all its notes); every agent a Claude model.
Recounted from the joined list: 286 limits, 125 on both lists, 146 on the first only, 15 on the second only.
Recounted from the last column of the row's `limits.csv`, the answers of the rules before they were mended against the list: 165 right, 90 wrong, 19 refused or said that they leave the point out, 12 with no rule.
Not recounted: "18 of the 41", the encoder's own count, where 41 is 17 faults that judges upheld and 24 that two later readers reported.
The "41 faults" in section 2 of the row's `NOTES.md` are another count, of the first questions.
The rules of Title 4 were written, and mended after a round of readers, before the list was made, so nobody has yet written a law's rules with the list in hand, and nothing here compares the two ways.
Five questions for people were later written over the list, and judges still upheld 69 faults in them. -->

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
- **The unit of a rule is the duty, not the sentence.**
  Contract sentences are often cut for readability, so a sentence that only adds a time, a condition or an exception to the duty before it goes on that duty, as one rule with one party and one act.
  A rule numbered by sentence (`Return rule 1`, `Return rule 2`) is the tell, and so is a `PARTY` that is a thing (`all machines`) with an "action" that is a state (`be due back`).
  Splitting to leaves, below, is for the limbs of one test inside a rule; it is not a licence to cut a rule, and restatements of one another are not limbs.
  The reasoning and the probes are in `writing-l4-rules`, source-patterns entry 5.12.
  Meng pointed this out on 2026-12-12, reading a whole-contract encoding whose payment clause was cut into two rules; the wording here is decided by Claude 2026-12-12, pending Meng's review.
- **A rule that states a clause and a function that answers for it are one encoding.**
  When a function answers a question about a clause (a due date, whether a remedy is available) and a rule states the same clause, have the rule call the function, or tie the two with a test: two encodings of one clause can drift apart, and a test of each on its own will not show it.
  A parameter that only reaches the wording, such as a number printed through `%n%` that the body never reads, is decoration, and `l4 check` reports nothing about a function's parameter that the body ignores ([`enc5-unused-parameter.l4`](../writing-l4-rules/references/entry-probes/enc5-unused-parameter.l4): "Check succeeded.", exit 0, `unstable` build at `c9fac6b8ca`, 2026-12-17).
  Read each parameter against the body, and record a number the text gives no use for as a gap.
  Found in a whole-contract encoding in December 2026, where a rule used a constant beside a function that applied the override, and a period was printed from a parameter the body did not read; the wording is decided by Claude 2026-12-17, pending Meng's review.
- **Supply what the text takes for granted.**
  A sentence often refers to something it never introduces: "the pickup date" takes a pickup for granted, and someone who hands the machine over; "the machine named in the hire form" takes a hire form for granted.
  A reader supplies these without being told, and the encoding should too, in the way a type checker infers a type nobody annotated: declare the entity, the event or the act the words presuppose, so that the rest of the encoding has something to point at.
  Do not wait for the source to say it, and do not leave a name dangling to stay literal.
  Record each one in the fork register as inferred, with the words that presuppose it and the other reading (take it as an input), so a reviewer can see what was supplied and reverse it cheaply.
  The limit is the burden: entities, events, the order in which things happen, and the standing to perform an act the text itself relies on may be supplied; a duty, a liability or a right that changes who owes what needs words in the source, or a question to a person.
  Supplying an event must not make a stated duty conditional on it: where the source states the duty outright and uses the event only to time it, keep the duty outright (source-patterns entry 5.12, "The first sentence decides").
  A round trip shows what you supplied: the regenerated text has a sentence the source lacks, and that sentence is the inference made visible, not an error.
  Meng put the principle on 2026-12-12 (the encoding skill has to trust its own model as much as we trust models to read between the lines); the limit and the wording are decided by Claude 2026-12-12, pending Meng's review.
- **What must be so is a lasting duty, not an act.**
  "Shall maintain insurance", "must at all times keep a register" and "no works during the exams" are about what goes on between two acts, and a trace holds only the acts: a ban on starting works says `FULFILLED` for works that started before the ban and never stopped.
  Write them with the library `lasting` (target `unstable`; [the page](https://legalese.com/l4/reference/libraries/lasting)): say in one small rule what each act does to the state, give the first and the last day, and name who is liable.
  Where the text first asks for the thing to be brought about ("set up within 60 days and keep"), decide which it means and record the other reading as a fork: a duty to set it up with a lasting duty in its `HENCE`, watched from `THE JOIN`, so that it is kept from the day it exists; or one lasting duty that begins on day 60, which forgives a gap before that.
  The time is an input if the text gives none.
  Name the act as the lapse itself (`cancel the policy`), and never as a report that carries yes or no.
  An undisturbed duty prints as the rule that watches it, `UNTIL ANY PARTY DOES act PROVIDED … HENCE …`, and not as "insured"; say in NOTES.md what that means, so that a reviewer does not take it for an error.
  A trace records what happened, and not who proved it: that the works stopped is for whoever writes the trace, and not a finding of the encoding.
  A number that is only tested when something is done, such as a ratio at the moment a dividend is paid, is an ordinary condition and not a lasting duty.
  Meng ruled the library, the lapse as the act, and what this paragraph says of printing and of traces on 2026-12-26 (`specs/todo/LASTING-DUTIES-SPEC.md` §1); the wording is decided by Claude 2026-12-27, pending Meng's review.
- **Where the text is silent, be silent.**
  Supplying what the text presupposes is not supplying what it leaves out.
  A situation the text does not address (a return date when no pickup is ever recorded) gets no default in the encoding, however ordinary the business practice: the duty stays untimed, or the answer is `NOTHING` or `REFUSE`.
  Record the silence in the fork register as a gap.
  A separate critique pass (step 8) then reads the source and the encoding and lists such gaps as opportunities for improvement, with what practice would do and what a clearer clause would say; it does not edit the encoding.
  Meng ruled this on 2026-12-12, on the example of a due date with nothing to count it from: "if the original text is silent, i guess we should be silent too in the encoding, and then a separate step would criticize the encoding and say that this feels like an opportunity for improvement."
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

- **One fact at a time, for every exported question.**
  Take one ordinary case, change one fact, run it, and look at which answers move.
  A condition in your table that moves nothing was dropped, or is hidden by another: set the case so that it alone decides, and try again.
  An answer that moves when the text gives it no reason to is a rule that reaches too far.
  Then set two grounds at once, and check that both are still visible in the answer.
- **Four checks that need no expected answer**, for rules that are right alone and wrong together:
  - _What hangs on another rule falls with it._ Make the main claim fail, or the main charge nothing: every supplement, percentage and extra that hangs on it falls to nothing.
  - _A way out that is offered must help._ Before a rule answers "only with a permit" or "only with the option", run the same case with the permit or the option; if that changes nothing, it is no way out.
  - _An unknown lies between the known._ Take a fact away: the answer says what is missing, or is one of the answers that the case gives with the fact filled in each way.
  - _Past a limit nothing grows._ Make the time or the sum larger than its limit: nothing that the limit covers rises.
- **Each leaf is tested for the difference it makes.** In an "or" list, each member alone gives yes and none gives no; in an "and" list, all give yes and each one missing gives no; the answers swap under a negation. Where two lists share a type, keep the member of the same name false in the other list. The full recipe is in "Split every list inside a phrase".
- **A failing assertion is a finding.** Never edit an expected value until it matches what the code computed. If the source and the encoding disagree, one of them is wrong, and which one is the interesting question.
- **Some tests are meant to fail.** When you transcribe a table of expectations that the law as enacted does not meet (a draft's test cases run against the final text), keep those in their own file, say how many are expected to fail, and count them. That file doubles as proof your harness can fail.
- **Test who owes what, not only the values.**
  An assertion on a date or a yes-or-no answer says nothing about who the encoding names as the party or which modal it writes.
  For each duty, write a `#TRACE` in which the party the source names misses the deadline, and read the breach it reports: it must name that party; for a permission with no `LEST`, check that not acting is no breach ([`enc6-who-owes-what.l4`](../writing-l4-rules/references/entry-probes/enc6-who-owes-what.l4)).
  `check.sh` counts assertions, not traces (step 7), so this is a reading, not a count, and a `PARTY` that is a thing checks and runs with no lint about the rule (`writing-l4-rules`, source-patterns entry 5.12).
- Test count is not a quality measure. In the comparison above, assertion counts ran from 149 to 871, and the encoding with the most was the one that departed from the source.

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

**It also writes down which builds checked the encoding.**
When it has run every module, it adds to a `checked_with` list in the `encoding.json` of the folder whose modules it ran one row for your `l4` (role `writer`) and, with the target `main`, one for the main build (role `main-check`).
A row holds the first line of that build's `l4 --version`, with trailing whitespace stripped, as `build`, its `commit`, the `role`, the `target`, the UTC date as `checked_at`, `basis: "measured"`, `clean`, and `modules_sha256`.
`clean` is true only when every module, on that build's own counts, shows no error other than its expected failed assertions, no refused assertion, and exactly the expected number of failures (none, unless the module is listed in `expected_failed`), when your `l4` printed what a real `l4 run` prints for every module (a crash or empty output is not clean), and, for the main build, when every module also read the same as on yours.
`modules_sha256` is the lowercase hex sha256 of the checked `.l4` files, sorted by basename in byte order (as with `LC_ALL=C sort`), each contributing its basename, a NUL byte, its bytes and a NUL byte, so a row can be told apart from a later state of the modules.
It is taken before the first module runs and again when the run ends, and if the two differ (a module was added or edited during the run, or removed after it had run) no row is written and a line on stderr says so.
A rerun replaces the row with the same `build` and `role`, keeps the rows for other builds, and changes nothing else in the file.
A build whose `--version` says `dev`, fails, or prints something that is not a build line gets no row of its own, and a line on stderr says so; the other build's row is still written.
Nothing is written, again with a line on stderr saying why, when `encoding.json` is missing, is not written one member to a line, is not writable or has other hard links, or already has a `checked_with` that is not a list.
The line on stdout that names the rows says `encoding.json`, not its path, so the output can be pasted into `NOTES.md`.
The exit status is the same with or without the recording.
`l4_version` in `encoding.json` is the older, coarser field and is left alone: it usually names an extension release (`1.6.98 (stable, L4 VS Code extension)`), not a compiler build.

**The duty check.**
A duty, ban or permission that takes no input and tests nothing is owed in every case, whatever the facts.
If the text puts a condition on it, the condition has to be in the rule: the bullet in step 5 on a rule and a function that answer for one clause says to have the rule call the function, or tie the two with a test, and a bare duty with its function beside it may have done neither.
The usual fault is a function beside the duty, over the same `@ref`, that only the tests call.
In the Supreme Court of Judicature Act row of `legalese/commons`, 20 of its 33 duty rules took no input and tested nothing; eight now call their function (that repository's pull request 277), and twelve are listed in its `NOTES.md` by kind.
Copy [`assets/bare-duties.py`](assets/bare-duties.py) beside `check.sh` and run it on the modules' folder:

```bash
L4=/path/to/l4 ./bare-duties.py .
```

It reads the parse that `l4 ast` prints, and lists each rule that imposes a duty, ban or permission, takes no input and tests nothing.
Under each that has a function beside it, it lists who does what, and the functions of the same module on the same lines that no duty calls, with their inputs.
Its last line counts the duty rules, those that take no input and test nothing, and those with such a function beside them; `check.sh` prints that line when the script is beside it.
It exits 0 whatever it finds: it is not a gate, and `check.sh` never fails for it.
Its silence is not an all-clear.
It does not see a duty that takes an input and tests nothing, such as one whose only input is the company's name, or a function in another module; the header of the script lists the rest.
`--joined` lists the other way round each duty that takes inputs and calls a function of the same lines.

For each rule it lists, either join the condition to the duty or say in `NOTES.md` why it is not joined (step 9).
First read what the function answers, with its inputs beside the party's act, which the listing prints, and join only when it answers that the duty applies or that it is lifted.

**It answers that the duty applies.**
Copy the function's `GIVEN` lines above the rule, and call the function on the answer that means the duty applies:

```l4
GIVEN `the matter is an appeal` IS A BOOLEAN
`joined prohibition` MEANS
    IF `bar on filing` `the matter is an appeal` EQUALS JUST TRUE
    THEN
        PARTY `the clerk`
        SHANT `file`
        HENCE FULFILLED
        LEST BREACH BY `the clerk` BECAUSE "filed"
    ELSE FULFILLED
```

That answer is `JUST TRUE` where the function says "the bar applies", and `JUST FALSE` where it says "the party may do the act" and the rule is the ban on it.

**It answers that the duty is lifted** (an exemption): write `IF` the function `EQUALS JUST TRUE THEN FULFILLED ELSE` the duty.
Such a function usually answers `JUST TRUE` or `NOTHING`, and its `NOTHING` is "the exemption does not reach the case", so the duty stands there; written the first way round, the duty vanishes for every party the exemption does not name.

Give each `#TRACE` of the rule the inputs for which the duty applies, after the rule's name, and add a `#TRACE` for which it does not: it ends `FULFILLED`, with nothing owed (for a lifted duty, the exempt case).
Every other caller of the rule passes the inputs too, a `HENCE` or `LEST` that names it as well as a `#TRACE`.
`l4 lts --contract NAME` takes only a rule that takes no input, so a joined duty leaves that list and shows in the `#TRACE`s.

Do not join these, and say in `NOTES.md` which kind each is:

- **The function answers whether the duty was kept**, or kept in time ("the person met the duty to answer"; "the notice was given within the period").
  Joined, a person who did nothing is told `FULFILLED`.
  A clock is of this kind when the time is all the text puts on the duty: a function that answers a date or an in-time verdict.
  A deadline on the duty is no reason to leave its condition off: "within 30 days after receiving the application, issue a certificate if he or she is satisfied" is joined to the function that holds "is satisfied".
- **An input of the function is the act, or a request for the act, and not a condition on it.**
  In the Supreme Court of Judicature Act row, the function beside s 44 takes "it is asked to reverse or substantially vary the decision ... on account of an error", and the court's act, reversing, is not the same as being asked to: joined, the ban would fail to arise when the court acts on its own motion.
- **The function mixes the condition with whether the duty was kept**, so that no function holds the condition alone.
- **No function holds the condition.**
  In a new encoding write it, as an input of the duty or as a function the duty calls; the note is for an older row that is not being changed.
- **A `NOTHING` that means a fact is missing, or that the text points outside itself, and not that the text does not reach the case.**
  `ELSE FULFILLED` says "nothing is owed", and for that arm the truth is "cannot tell".
  Read each `NOTHING` arm of the function; if any is of that kind, the duty refuses there: `CONSIDER` the function, the duty on the answer that means it applies, `FULFILLED` on the other, `WHEN NOTHING THEN REFUSE "<what is missing>"`. `main` reads `REFUSE` from build 109, so a `main` encoding that must run on an earlier build leaves such a duty as it is and says so in `NOTES.md`.
  Test whether the duty reaches the case before the missing fact: a case the duty does not reach is `FULFILLED`, not a refusal.
  The function's `NOTHING` cannot tell the two kinds apart: where its arms are of both, test the missing fact itself, which then has to be an input of the duty, and where there is none, leave the duty as it is and say so in `NOTES.md`.
  A refusal refuses the whole `#TRACE`: where several duties are joined with `RAND`, one missing fact refuses all of them, and `check.sh` does not count a refused `#TRACE`, so read the traces' output.

Three cautions on joining:

- **The inputs are read once, on the day the trace starts.**
  A condition that becomes true during the trace ("where an application is pending, no second application", the first application being made on day 1) is not true on day 0, and the joined ban answers `FULFILLED` for the second application where the bare rule answered `BREACHED`.
  Where the text makes the duty begin with an event inside the trace, start it in that event's `HENCE`.
- **Two functions beside one duty**, one for "applies" and one for "is lifted", are joined together: `IF applies EQUALS JUST TRUE AND NOT (lifted EQUALS JUST TRUE) THEN` the duty `ELSE FULFILLED`.
  Once the duty calls the first, it takes an input and the script stops listing it, so it will not remind you of the second.
- **A permission that holds "only if"** needs a ban on the act without the condition as well: joined alone, a party who lacks the condition and acts is `FULFILLED`.

Meng approved adding this check on 2026-12-28; the wording is decided by Claude 2026-12-28, pending Meng's review.

### 8. The independent test pass

Start a **fresh session** — one that has not seen your encoding — give it the brief and the sources, and have it decide what the answers should be **before** it opens the encoding. Only then does it read the encoding for names and write `tests-independent.l4` asserting those answers.
Every assertion that fails, or that the encoding refuses (a warning, with exit code 0), is a disagreement between two readings of the source.
**Do not settle those yourself, and do not let the test author do it:** give them to a third session that writes its own answer first.
In the encodings that step 3 speaks of, encoders settled their own disagreements; in about a fifth of the cases where they gave way and a third session was sure of the answer (54 of 279), they had given up the right one (in most of the others giving way was right).
Prompts for this, for an optional adversarial reviewer and for an optional critique pass that lists the source's silences as opportunities are in [`references/second-pass.md`](references/second-pass.md).

If the encoding has a seat file, which the Commons guide asks for, have a fresh reader go through its questions before you deposit it, as the guide says under [Before a question is published](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#before-a-question-is-published), and name in `NOTES.md` any question you left out.

### 9. Write NOTES.md

A reviewer reads this first. It carries:

1. **What is encoded and what is not**, in a paragraph — the scope, stated as provisions.
   With it, **every seat** the encoding is written from, under a `## Seat` or `## Seats` heading.
2. **The coverage table** from step 3, or a link to it, with no row left `deferred` (or with the reason if some are), and the list of rows that no rule reads, each with its reason.
3. **The fork register**: every ambiguity you met — the readings you saw, the one you took, and why, with the text that licenses each reading.[^judgment-calls]
   A fork resolved by a court or the regulator says who settled it. "No ambiguities found" is a claim a reviewer will not believe; if you found none, say where you looked.
   Splitting a list opens forks that a long name hides: whether a list used twice must match (the harm caused being one of those intended), whether separate lists may be satisfied by different acts, and whether a noun is implied by its qualities. Register each.
   Link `ODDITIES.md` (step 2a) here, and say how many entries it has from the reading and how many from the encoding.
4. **An answer table** where the subject has one — the fee for each service in each vintage, the threshold for each grade — with the provision cited per cell.
5. **What `check.sh` prints**, main columns included, and the main build it compared with, and which failing assertions are expected, and why.
   Also the **target** the encoding was written for, `main` or `unstable`.
6. **Open questions** for a domain expert.
7. **Copied modules**, if any (step 5): for each module copied from another encoding, the folder it came from, the commit it was copied at, and its `sha256`.
8. **Duties that take no input**, from `bare-duties.py` (step 7): for each rule it lists, how it was settled, either joined to its condition or why not (the text puts no condition on it; the function answers whether the duty was kept, or a clock runs from an event, or the duty is to be done before one; one of the function's inputs is the act; no function holds the condition; a missing fact the duty cannot refuse on).
   A new encoding lists each one, or says the script lists none.
   `check.sh` prints the count and never fails for it; a new encoding settles every rule the script lists, and the reviewer reads that list.

[^judgment-calls]:
    Why every reading, and not only the one taken: an ambiguity is a judgment call, and people working with an agent tend to take the reading it argues for.
    In a randomised study, 50 analysts doing a causal-inference task with Claude Code went with the agent's lean on 86% of four such choices, where about 50% would mean the lean made no difference; 77% later repeated the agent's arguments, and 15% credited it (Herdağdelen, Joren and Tamkin, ["How AI agents shape experts' judgment calls"](https://www.anthropic.com/research/agents-judgment-calls), Anthropic, 27 October 2026).
    The authors note that such deferral is hard to catch, because "the work can look sound whichever option is chosen", and suggest that agents make the best case for each option.
    The study is of one statistics task, with one model and leans the authors strengthened on purpose, not of law; the register is where a reviewer can see the reading you did not take, and choose it.

### 10. Deposit it in Commons

The repository is [`legalese/commons`](https://github.com/legalese/commons).
What a contribution must look like is in its [encoding guide](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md); [`references/commons-deposit.md`](references/commons-deposit.md) has the commands.
In short: `subjects/<jurisdiction>/<slug>/` for the law, with a record of each linked source in `registers/source-bundle/`, and `encodings/<name>/` for your encoding of it.
Members of the Legalese GitHub organisation commit to `main`; anyone else is welcome through a fork and a pull request.

### 11. Hand it over

Mark the encoding `draft` in `encoding.json` and say, in its `not_reviewed` note, that no domain expert has read it against the source yet.
The review that turns `draft` into `reviewed` is a human who knows the law reading the modules section by section against the source — the pipeline calls it HG1 — and nothing automated substitutes for it.

## The failures seen most often

Each of these is a way for an encoding to look finished and not be:

| failure                                                           | what prevents it                                                                                                       |
| ----------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| a fifth of the Act encoded, every check green                     | the coverage table (step 3)                                                                                            |
| an oddity in the source seen in passing and never written down    | the reading for trouble (step 2a)                                                                                      |
| the same person declared three ways in three chapters             | nouns first (step 4)                                                                                                   |
| one 2,000-line module nobody can review against the source        | split along the source's structure (step 5)                                                                            |
| a home-made `Unresolved` value instead of `REFUSE` / `MAYBE`      | step 5, and `writing-l4-rules`' page 11                                                                                |
| a number from the amended text answering for the original         | vintages as inputs (step 5)                                                                                            |
| a condition dropped, or an exclusion that takes too much          | a row for each condition (step 3); one fact at a time (step 6)                                                         |
| an unknown kind gets the ordinary answer                          | a refusal for what the text leaves unanswered or you have not encoded (`writing-l4-rules`, "Where the encoding stops") |
| a right answer given up in a disagreement                         | a third session settles it (step 8)                                                                                    |
| a list of alternatives hidden inside one name                     | one leaf for each alternative (step 5)                                                                                 |
| tests that restate the code, so they cannot fail                  | tests from the source; the independent pass (steps 6, 8)                                                               |
| an expected value edited until the test passed                    | a failing assertion is a finding (step 6)                                                                              |
| "all green" over a run with failed or refused assertions          | `check.sh`, not the exit code (step 7)                                                                                 |
| valid-looking syntax rejected by an old binary                    | a current `l4` (step 0)                                                                                                |
| an encoding only an `unstable` binary can read, filed for `main`  | the target check in `check.sh` (step 7)                                                                                |
| a thing as `PARTY`, or one duty cut at a full stop into two rules | the duty is the unit (step 5); a trace per duty (step 6)                                                               |
| a rule and a function for one clause that disagree                | one encoding per clause (step 5)                                                                                       |
| a duty owed in every case, its condition in a function            | `bare-duties.py` (step 7)                                                                                              |
