# Fault classes in formalizations of law

Each class below is a way that a formalization of a legal text goes wrong, named so that a review can say "S1, here are the words" and the author can check.
The classes come from what the field has run into since the 1980s ([lineage.md](lineage.md)) and from mistakes met while encoding statute and contract in L4.
They are about the **formalization**, not the law: a sentence of statute can also be defective, and that is a different finding (see "Two kinds of finding" in [SKILL.md](../SKILL.md)).

Each entry has four parts.
**Tell** is what you can see on the page without running anything.
**Who is treated differently** is the consequence, because a class with no such person is a curiosity and not a fault.
**L4** says what the language does to make the fault visible or impossible, and names the pages of the L4 documentation to read, by slug: `reference/regulative/PARTY` is `https://legalese.com/l4/reference/regulative/PARTY.md`, and [`writing-l4-rules`](../../writing-l4-rules/SKILL.md) says how to find any other page.
Where a worked example in `assets/examples/` shows the fault, it is named.

## Contents

- Force: what kind of norm the words create. [F1](#f1-must-be-read-as-must-do), [F2](#f2-must-do-read-as-must-be), [F3](#f3-may-collapsed-into-one-thing), [F4](#f4-contrary-to-duty-chains-flattened)
- Scope and connectives. [S1](#s1-a-quality-attached-to-the-wrong-noun), [S2](#s2-list-connectives), [S3](#s3-priority-words-flattened-into-a-condition), [S4](#s4-negation-and-unless)
- Closed world and defaults. [C1](#c1-absence-read-as-falsity), [C2](#c2-presumption-or-deeming-read-as-duty-or-fact), [C3](#c3-open-standards-with-no-decider)
- Time. [T1](#t1-the-period-starts-at-the-wrong-event-or-is-counted-wrongly), [T2](#t2-clocks-that-stop-restart-or-extend), [T3](#t3-the-wrong-version-of-the-law), [T4](#t4-start-events-read-as-a-gate-on-the-right)
- Definitions and references. [D1](#d1-a-defined-term-used-outside-its-definition), [D2](#d2-includes-read-as-means), [D3](#d3-a-stale-or-unresolved-cross-reference)
- Quantities. [Q1](#q1-boundaries-and-bands), [Q2](#q2-rounding-units-and-rates-per-period)
- Parties. [P1](#p1-an-actor-the-text-does-not-name)
- Method: errors in how the formalization was made or described. [M1](#m1-the-paraphrase-replaces-the-text), [M2](#m2-tests-that-restate-the-encoding), [M3](#m3-a-proof-of-the-wrong-property), [M4](#m4-counts-that-claim-coverage), [M5](#m5-a-headline-that-outruns-the-evidence), [M6](#m6-a-reviewer-from-the-same-family)

---

## Force: what kind of norm the words create

### F1. Must-be read as must-do

**Tell.** A "must", "shall", "is of no effect", "remains in effect", "is discontinued" or "is payable" whose grammatical subject is a thing (a pension, a notice, a requirement, a time limit) and which names no one who has to act.
The formalization has a `duty`, a `MUST` or an `obligation` for a body that appears nowhere in the sentence ("the Minister", "the court", "the council"), or a field named `actor` filled in from outside the quoted words.
**Who is treated differently.** Nobody can breach a state of affairs, so the encoding either has a breach no one can commit or no answer to the question the sentence settles: is this pension still payable, is this requirement still in effect today.
**L4.** The sentence settles a state, so it is a `BOOLEAN` decision, or a function to an enum, over the facts that change the state.
The test is three questions, in order: does the sentence name a party, an act, and a consequence of omitting it?
Three yeses is a duty and anything else is a decision (`concepts/legal-modeling/constitutive-vs-regulative`, `reference/functions/DECIDE`).
Worked example: [cpn-effect-pending-appeal.l4](../assets/examples/cpn-effect-pending-appeal.l4).

### F2. Must-do read as must-be

**Tell.** An agentless passive ("the return shall be filed", "notice shall be given") whose act is plainly a human one, formalized as a boolean `filed` or `notified`.
Or a duty flattened to a precondition of a later rule, so that omitting it has no consequence of its own.
**Who is treated differently.** The person who failed to act, and the person who relied on the act being done: the encoding has no breach, no deadline and no remedy.
**L4.** Name the party and the act, and record the choice of party as a fork, because the text did not make it: `PARTY … MUST … WITHIN … HENCE … LEST …` (`reference/regulative/PARTY`, `reference/regulative/consequences`).
Where the party is named elsewhere in the same section, say where.
Where it is named nowhere, a boolean is a defensible reading only if the encoding says that it chose not to model the duty.

### F3. "May" collapsed into one thing

**Tell.** Every "may" formalized the same way. "Probate may be granted to X" is an eligibility test, "the court may order" is a power held by the court, "the tenant may terminate" is a permission, and "in its sole discretion" says whose judgement decides.
**Who is treated differently.** Whoever the permission protects, and whoever asks "must it be granted?": a boolean says "allowed" and cannot say "required".
**L4.** Passive may: a `GIVETH A BOOLEAN` eligibility test (`reference/functions/DECIDE`). Active may: `MAY`, whose omission is never a breach (`reference/regulative/PARTY`). Discretion: compute the default and say who is eligible, do not pick. Mandatory against discretionary outcomes: "the court shall make an order" is a `MUST`, and "the court may make an order if it considers it reasonable" is a `MAY` with the reasonableness as a condition.

### F4. Contrary-to-duty chains flattened

**Tell.** "If P fails to do so, P must …", "in default of payment, interest accrues and the creditor may …": a second norm that applies only once the first is broken, written as an independent duty or folded into a condition.
**Who is treated differently.** The party in breach: the encoding either never reaches the reparation or applies it to someone who has not breached.
**L4.** The reparation is the `LEST` branch of the first duty; termination for breach is a fact the first duty produces, and the remedy is the second duty (`reference/regulative/consequences`, `concepts/legal-modeling/regulative-rules`).
**Seen in.** Chisholm's contrary-to-duty paradox (1963) is the standard reference for why obligations that apply only once another is broken are hard to state in standard deontic logic. Governatori (2015) presents a contrary-to-duty and derived-permission paradox and argues that temporal logic may not suit real-life norms. Before accepting a claim that an encoding "handles" reparations, ask for the trace in which the first duty is broken.

---

## Scope and connectives

### S1. A quality attached to the wrong noun

**Tell.** One `BOOLEAN` per section for a whole condition ("persistent", "reasonable", "continuing"), so the same word looks like the same fact in two sections.
**Who is treated differently.** The person on whom the two sections give inconsistent answers: a power that issues on a fact, and a ground of appeal that treats a different thing as having that quality.
**L4.** Declare what the words describe as its own record, put the quality on it as a field, and reuse that field wherever the text states the quality; a section that attaches it to another noun then fails to type-check, and the encoder must say which reading it takes.
Worked example: [cpn-attribute-on-the-noun.l4](../assets/examples/cpn-attribute-on-the-noun.l4), which also has the discriminating example, one act once whose effect goes on.

### S2. List connectives

**Tell.** An "and" or "or" at the end of a list read as applying to the whole list, or a list with limbs numbered (a) to (d) where the connective sits after (c) only; a list that mixes the two; "any of", "each of", "both … and", "either … or".
**Who is treated differently.** Anyone on the boundary between "all of these" and "any of these".
**L4.** One limb per line, the connective at the start of each, and layout carries the bracketing: an operator written further left applies to all the lines above it (`reference/operators/logical`). `...` is `AND` and `..` is `OR` (`reference/operators`); every limb but the last takes the short form, and the last takes the keyword the text spells.
"All of the following" after a chapeau is an `AND` of the limbs and "any of" an `OR`; "residents of A and B may apply" is a union, so an `OR`; for "either … or", test the case where both hold; a list that mixes "and" with "or" has a bracketing the encoding must state.
**Seen in.** Allen (1957) is the early statement that symbolic logic can be applied to drafting and interpreting legal documents.

### S3. Priority words flattened into a condition

**Tell.** "Subject to section 5", "notwithstanding anything in this Act", "except as provided", "provided that" written as one more `AND NOT` in one flat boolean, so that no rule is ever above another and the order of rules in the file silently decides.
**Who is treated differently.** The person the special rule was written for.
**L4.** L4 has no `SUBJECT TO` or `NOTWITHSTANDING` keyword. Write the priority as the order of a first-match `BRANCH`, the overriding rule first, with a comment that says whose order it is (where the Act states none, it is the encoding's, and the comment must say so); or as an `UNLESS` that names the overriding rule; or in the name of the decision.
A proviso does one of two jobs: "provided that:" before a list is an `AND`, and "provided, however, that" carves a case out.
Pages: `reference/control-flow/BRANCH`, `reference/operators/UNLESS`, `concepts/legal-modeling/default-reasoning`.
**Seen in.** Catala (Merigoux, Chataing and Protzenko, 2021) makes the exception a first-class part of its default calculus, which is the prior art to name when a formalization has no way to say "this rule gives way to that one".

### S4. Negation and "unless"

**Tell.** "No will shall be valid unless it is in writing" formalized as `NOT valid OR in_writing` without saying which side is the requirement; a double negative resolved by guesswork; "not … unless … " in a list.
**Who is treated differently.** The case where the condition fails: the text says what is not valid, and a loose negation can make it a different fact.
**L4.** "No X unless C" is "X only if C": write C positively, as one of the requirements for X, and not as an exception (`reference/operators/UNLESS` is for the exception). "Not via any of (i), (ii) or (iii)" is `NOT (i OR ii OR iii)` (`reference/operators/logical`). Write both limbs of any `NOT (a OR b)` and test the case where only `a` holds.

---

## Closed world and defaults

### C1. Absence read as falsity

**Tell.** A rule that fires because a fact is not recorded ("no notice has been given, so …"), a default of `false` in a record, or a negation that tests a lookup that may have failed.
**Who is treated differently.** The person whose fact is missing from the file but true in the world.
**L4.** An input has to be supplied, so a missing fact has to be given a value on purpose; use `MAYBE` where the text allows "not yet known", and answer `NOTHING` where no period is running yet.
Where the text says what follows from the absence ("…, if any"), match the `MAYBE` with `CONSIDER` and give that case its answer; input the text rules out, such as a date that does not exist, is a `REFUSE` and not a default.
Pages: `reference/types`, `reference/control-flow/CONSIDER`, `reference/libraries/negation-as-failure`, `reference/control-flow/REFUSE`.
Worked example: [crua-time-limit-from-the-latest-event.l4](../assets/examples/crua-time-limit-from-the-latest-event.l4), where a missing event gives `NOTHING` and not a date in the past.
**Seen in.** The British Nationality Act as a logic program (Sergot et al., 1986) wrote the Act's "not" as negation as failure, and Leith's contemporaneous critique (1986) is titled "Fundamental errors in legal logic programming".

### C2. Presumption or deeming read as duty or fact

**Tell.** "Must be taken", "shall be deemed", "shall be presumed", "unless the contrary is proved" formalized as a duty on someone, or as a fixed fact with the rebuttal dropped.
**Who is treated differently.** The party who can rebut: the encoding has taken the exception away.
**L4.** A function over the facts whose exceptions are inputs of their own. "Shall be deemed": a decision named for the deeming, used wherever the deemed fact is needed, with its reach stated. "Unless the contrary is shown": the presumed conclusion is a decision, and whether anyone has shown the contrary is its own input.
Worked example: [crua-presumption-with-rebuttal.l4](../assets/examples/crua-presumption-with-rebuttal.l4).

### C3. Open standards with no decider

**Tell.** "Reasonable", "unreasonable", "satisfied on reasonable grounds", "in the opinion of the Registrar" as a boolean field that tests itself, or as a threshold the encoder invented.
**Who is treated differently.** The party whose case turns on the standard: the encoding appears to decide what only a person or court decides.
**L4.** Make the determination an input with a record of who made it, compute the default and not the discretion (and say in a comment what was not modelled), and say that the standard is open: a field named in the standard's own words, which someone has to answer.
**Seen in.** Hart's "open texture" (_The Concept of Law_, 1961, ch. VII) is the usual reference; the practical point is that the encoding should show where a person decides, not hide it.

---

## Time

### T1. The period starts at the wrong event, or is counted wrongly

**Tell.** `date + N days` where the text says "N days beginning with the first day after these have all happened", "after the later of", "not later than", "within"; a period counted without saying whether its first day counts; a deadline that is a day early or a day late.
**Who is treated differently.** Everyone on the last day, and everyone for whom a later event moves the start.
**L4.** The start is the latest of the events (and none while one has not happened); the count follows the text's own convention ("beginning with" counts the first day, "on or before" includes the last); months, years and business days are counted on the calendar, not as a number of days; put a test on each edge.
Pages: `reference/libraries/daydate`, and `reference/regulative/consequences` for `WITHIN`.
Worked examples: [crua-time-limit-from-the-latest-event.l4](../assets/examples/crua-time-limit-from-the-latest-event.l4) and the period counting in [crua-presumption-with-rebuttal.l4](../assets/examples/crua-presumption-with-rebuttal.l4).

### T2. Clocks that stop, restart or extend

**Tell.** A time limit with "the period stops running while", a grace period, an extension by agreement, "unless the trader and the consumer agree that it may be exercised later", formalized as a fixed number of days.
**L4.** Make the stop and the extension inputs and test the end date with and without them; a grace period is a second deadline, with its own consequence (`reference/regulative/consequences`).

### T3. The wrong version of the law

**Tell.** Today's text applied to an event in the past, or the version at the event applied to a decision made later, with no statement of which; a repealed section with nothing under it; commencement and transitional provisions dropped.
**Who is treated differently.** Anyone whose facts straddle a commencement or an amendment.
**L4.** Say which instant fixes the version (the event, or the decision) and make it an input; where an amendment changes the shape of a rule, write each version and choose between them by that date; keep a repealed section as a labelled stub that nothing calls; and treat commencement and savings as rules.

### T4. Start events read as a gate on the right

**Tell.** A period that runs from "after these have all happened" formalized as "the right can be exercised only once they have all happened", often as a `started and today <= limit` test; a clause saying the limit "does not prevent" acting earlier, left out.
**Who is treated differently.** The consumer who acts before the events are complete, and the consumer whose counterparty never completes its part: on the gate reading the right never opens, and the counterparty holds a veto the text does not give.
**L4.** Separate two questions that the text keeps apart: is the right open, and when does the period end. The end is a `MAYBE DATE`, `NOTHING` while the clock has not started; `NOTHING` then means no limit is running, not that the right is closed. For the saving sentence ("Nothing in this clause prevents …"), write the right it saves as a rule that does not read the facts the other clause turns on, and assert that it answers the same way whichever way they go.
Worked example: the availability function at the end of [crua-time-limit-from-the-latest-event.l4](../assets/examples/crua-time-limit-from-the-latest-event.l4).

---

## Definitions and references

### D1. A defined term used outside its definition

**Tell.** One word with two definitions at different scopes ("in this Act" and "in this Part"), a defined term used before it is defined, or a definition that does not say whether it governs this clause.
**L4.** Put each definition under the `§` heading of the section or Part it governs, in the source's own word; the same word can then be defined in two sections, and is qualified where it is used (`reference/syntax`, "Sections").
Where the source runs several conditions together without labels, give each its own name; where the source defines a term, keep it one term.

### D2. "Includes" read as "means"

**Tell.** An open list ("includes", "including but not limited to", "or other similar circumstance") closed into an enum, so that the next case the text covers is refused.
**L4.** "Means" fixes a term (`reference/functions/MEANS`). "Includes" names examples: write them and a limb for the rest, phrased as a question someone has to answer. If a closed list would refuse a covered case, keep the open standard visible (C3).

### D3. A stale or unresolved cross-reference

**Tell.** A reference to a section that was renumbered or repealed, a reference to a provision outside the slice encoded, a "has the meaning given by" that points nowhere.
**Who is treated differently.** The person the cited provision was meant to reach.
**L4.** Cite each rule's source with `@ref` (`reference/syntax`), and keep cross-references as data with a test that each resolves; where the cited provision is outside the slice encoded, say in a comment which reading you took. Check the cited words against the source with `srcrefs.py` in the [`encoding-a-subject`](https://github.com/legalese/commons/tree/main/.claude/skills/encoding-a-subject) skill.
Read the target before calling a reference dead: most references that look dead are ones a parser misread.

---

## Quantities

### Q1. Boundaries and bands

**Tell.** "Exceeds" read as "at least", bands that do not meet or overlap, "not more than" read as strict, a cap that is applied before the floor.
**L4.** Write the comparison the text says (`reference/operators/comparisons`): "at least" and "not less than" include the boundary, "exceeds" does not; apply a floor and a cap in the order the text gives them; test the value on each boundary and one either side.

### Q2. Rounding, units and rates per period

**Tell.** Money rounded in the wrong direction or at the wrong step; thousands and units mixed; "15% per annum" applied for a part of a year without saying how.
**L4.** Round with the built-in that goes the way the text says: `FLOOR`, `CEILING` or `ROUND`, and `TRUNC` goes toward zero, so it is not `FLOOR` for a negative amount (`reference/builtins`). Name a rate with its period ("per annum") and derive every other period from it in one place. Give the unit in the name of the thing.

---

## Parties

### P1. An actor the text does not name

**Tell.** "The Minister", "the Commission" or "the court" supplied as the bearer of a norm because someone has to carry it out.
**L4.** An office is a party and a name is not: the offices are the values of the party type (`reference/regulative/PARTY`), and "the grantee" is the role the case fills, a field of the case. State in the encoding that the party was inferred, and from what, as a fork. See F1 for the case where nobody bears the norm at all.

---

## Method: errors in how the formalization was made or described

### M1. The paraphrase replaces the text

**Tell.** The label (`kind`, `actor`, `conditions`) is attached to the encoder's own words, and the source words are a fragment or missing; the quoted words do not carry the force the label claims; a restructured rule that cannot be set beside the source.
**Who is treated differently.** The next reader, who cannot tell which part of a rule is the law and which is the encoder.
**L4.** Keep the source's shape and its words in the rule (isomorphism: Bench-Capon and Coenen, 1992), cite each rule with `@ref` (`reference/syntax`), and check that every quoted run is present in the source (`srcrefs.py` in [`encoding-a-subject`](https://github.com/legalese/commons/tree/main/.claude/skills/encoding-a-subject)).
Ask of a labelled corpus how often the quoted words alone carry the force the label claims.

### M2. Tests that restate the encoding

**Tell.** Expected values computed by the same reading that wrote the rule; assertions written after the code from what the code returns.
**L4.** Tests are taken from the source (worked examples, tables), then an independent pass writes more; each fork gets a discriminating example whose answer differs under each reading ([`second-pass.md`](https://github.com/legalese/commons/blob/main/.claude/skills/encoding-a-subject/references/second-pass.md) in `encoding-a-subject`).

### M3. A proof of the wrong property

**Tell.** "Machine-checked" or "N theorems" offered as evidence that the encoding is right. A kernel checks that the conclusion follows from the rules as typed, not that the rules say what the statute says.
**L4.** Say what each theorem or assertion establishes: faithfulness to the source needs the source on one side of the comparison.

### M4. Counts that claim coverage

**Tell.** "N Acts formalized" or "N rules" where the units are not the same kind of thing: a section stored as labelled text, a cross-reference check and a rule that computes an amount are three different levels.
**L4.** State the level of each unit, from the published files and not from the description: structure, decisions and arithmetic, or obligations over time (the three levels in [the tracker's CONTRIBUTING.md](https://github.com/legalese/legal-formalization-resources/blob/main/CONTRIBUTING.md)).
A duty or permission stored as a sentence of text with a label is structure.

### M5. A headline that outruns the evidence

**Tell.** A finding stated in stronger words than the files support: a count of unresolved references presented as a count of errors in the law; a difference between two renderings of one table presented as a defect in what it records.
**L4.** State the finding in the text's own terms, say how it was checked (a script, a proof, a person reading) and by whom, and say what it does not show.

### M6. A reviewer from the same family

**Tell.** The model that drafted the rules, or one of its family, is also the one that judged them.
**L4.** Say which model family drafted and which judged, treat agreement within a family as weak evidence, and give the second reader the source and the draft and not the drafter's notes ([`second-pass.md`](https://github.com/legalese/commons/blob/main/.claude/skills/encoding-a-subject/references/second-pass.md) in `encoding-a-subject`).
