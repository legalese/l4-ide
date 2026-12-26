# The second pass: an independent test author, a third session to settle, and optionally a refuter

Each of these runs in a **fresh session** that has not seen the encoding being written.
That is the whole point: a session that watched the encoding being built shares its reading of the source, and its tests will agree with the code for the same reason the code is wrong.

## The independent test author

In the 2026-09-21 comparison this was the one extra stage that caught something: it wrote an expectation from the source, the encoding disagreed, and the disagreement was the one reading the comparison later scored as a departure from the source.
Hand it the brief, the sources and the encoding directory, with this prompt:

> You are an INDEPENDENT TEST AUTHOR. An L4 encoding of this subject is in `ENCODING_DIR`.
> Read the brief at `BRIEF` and the SOURCES in `INPUTS_DIR` first, and decide, from the sources alone, what the answers to a set of scenarios should be.
> Write those answers down before you open the encoding.
> Only then open the encoding, to learn its exported names, and write `ENCODING_DIR/tests-independent.l4` asserting the answers you decided.
> Cover: every cell of the answer table the brief asks for, in every vintage; every threshold on both sides; every date edge on both sides; at least one scenario per route through each schedule or list of conditions; commencement.
> An assertion that FAILS is a finding: leave it failing and list it, with the provision you read it from.
> Do not edit any other file.
> Run the file and report the numbers `check.sh` prints for it.

Do not resolve a disagreement by deleting the assertion.

## The third session, which settles the disagreements

Do not settle the disagreements yourself, and do not let the test author do it.
Whoever wrote an answer cannot see their own reading from outside.
Give all the failing and all the refused assertions to one third session, as questions, with the source and the brief; `check.sh` counts both.
Put the two answers in a separate file, without saying whose is whose: several sessions that were given them on the same page as the questions read them before they had an answer of their own.

> You SETTLE disagreements about what a text says. The brief is at `BRIEF`, the sources in `INPUTS_DIR`, the questions in `QUESTIONS`.
> For each question, read the provision and whatever else bears on it, and write your own answer, with the provision, in `OWN` before you open `ANSWERS`.
> Then open `ANSWERS`, which gives two answers to each question without their authors.
> Say which is right, that both are, that neither is, that the text leaves it open, or that it is silent; quote the words that decide, and mark each verdict `sure` or `a guess`. Where the text leaves it open, say which reading you lean to.
> Do not open the encoding or its tests.

Then carry the verdicts out.
Where the encoding was wrong, mend the rule and keep the assertion, and before you mend it write two neighbouring cases beside the one that failed, so that the rule is mended and not the case.
Where the test author was wrong, fix the assertion and say why in `NOTES.md`.
Where the text leaves it open, or the verdict is a guess, open a fork in the register with both readings; the encoding answers with the one the third session leans to, and the register says so.
Where the text is silent, the refusal stands, and the register records the gap (step 5, "Where the text is silent, be silent").
If the text plainly contradicts a verdict, do not carry it out: put it in the register for a person.

## An adversarial refuter (optional)

Worth running on a subject with many constants or many dates, where one wrong cell is easy to miss.
Run one session per lens; each gets the brief, the sources, the encoding, and:

> You are an ADVERSARIAL REFUTER. An L4 encoding of this subject is in `ENCODING_DIR` with its `NOTES.md`.
> Your job is to find where it is WRONG against the sources.
> You are rewarded for every confirmed discrepancy and penalised for every false one, so every finding carries evidence: the probe you ran (an `#EVAL` in a scratch file OUTSIDE `ENCODING_DIR` that imports the modules) and the source text, with the provision cited.
> Classify each finding: `wrong-answer`, `silent-gap`, `invented-default`, `scope`, or `cosmetic`.
> Do not edit anything under `ENCODING_DIR`.
>
> Your lens: ⟨one of the lenses below⟩

Lenses that have paid off:

- **The answer table.** For every cell the brief asks for, in each vintage, read the source cell yourself and probe the encoding for the same cell. A number that matches for the wrong reason — the wrong provision cited, the wrong thing it attaches to — is a finding.
- **The law and its dates.** Check every provision in scope line by line: thresholds, routes through each schedule, validity and renewal, commencement and transitional dates. Probe boundary values — a threshold exactly at the limit, a date exactly on the edge. Every earlier-of or later-of deserves a probe on each side.
- **The lists.** For every list in the source, inside a phrase too: is each alternative its own leaf? For a list used twice, is the way the formula combines them the reading the source supports? Does a noun exist only through its qualities? Does any `@desc`, caption or finding state a narrower reading than the formula?
- **Refusals, defaults and scope.** Find every place the encoding answers something the sources do not: a default supplied where the text is silent, a vintage borrowing a number from another, a `FALSE` or `0` where `REFUSE` was owed. Check the reverse too: a `REFUSE` where the source does answer.

Then a repair session — or you — takes each finding to the source.
Where the provision plainly bears the finding out, fix the encoding and add an assertion that would have caught it, with its neighbours.
Anything less plain is a disagreement like any other: give it to the third session, and record the verdict.

## A critique pass for opportunities (optional)

The refuter looks for what the encoding got wrong.
This pass looks for what the source left open, and it never changes the encoding.
The encoder was told to stay silent where the text is silent, so the silences are in the fork register; this pass reads them against the source and says which are worth a person's attention.
Run one session with the brief, the sources, the encoding and its `NOTES.md`, and:

> You are a CRITIC. An L4 encoding of this subject is in `ENCODING_DIR` with its `NOTES.md`.
> Do not edit anything under `ENCODING_DIR`, and do not state what the law is.
> For each place where the source is silent, ambiguous, or has two provisions pulling in opposite directions, write one entry: the words (quoted, with the provision), what the encoding does there (it is silent), what a business would ordinarily do, and what a clearer clause would say.
> Rank the entries by who would be treated differently if the gap were read one way or the other.
> Say which gaps the encoding already records and which it does not.

Where the encoding has duties, add two questions to the prompt: for each `MUST`, does the named party perform the act ([5.14](../../writing-l4-rules/references/source-patterns/05-duties-powers-consequences.md#e5-14)), and is any "must not be required to" a property of the routes and not a `SHANT` ([5.16](../../writing-l4-rules/references/source-patterns/05-duties-powers-consequences.md#e5-16))?
The output is a list for the person who owns the source, not a list of defects in the encoding.
A gap in the source is a finding about the source.

## What not to expect

In the comparison, a full pipeline of refuters, repairers and integrators cost about ten times a single encoder and produced no more faithful answers.
Its final integrator also **overruled** the independent test author's objection — the one the comparison later sided with.
So no stage is accepted automatically: the third session reads the source for itself and answers before it sees either side, and a verdict that the text plainly contradicts goes to a person.
