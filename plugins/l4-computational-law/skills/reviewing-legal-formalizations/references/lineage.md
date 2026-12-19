# What the field has already run into

A formalization of law is not a new kind of object.
People have been writing statutes as logic since the 1980s, and most of the mistakes in [fault-classes.md](fault-classes.md) were made, named and argued about then.
This page lists the lines of work a reviewer should recognise when a project reinvents one of them, what each exposed, and which fault classes it bears on.

Every reference below was looked up against OpenAlex on 2026-12-15 for title, year and venue.
The one-line descriptions say no more than the title or the abstract supports.
Read the source before quoting any of them.

## Statute as a logic program, and the first critique

Sergot, Sadri, Kowalski and others (1986), "The British Nationality Act as a logic program", _Communications of the ACM_, wrote a whole Act as a logic program.
Its "not" is negation as failure, so a fact that is not recorded counts as false: see **C1**.
Leith (1986), "Fundamental errors in legal logic programming", _The Computer Journal_, is a critique from the same year.
Bench-Capon, Coenen and Orton (1993) later wrote "Argument-based explanation of the British Nationality Act as a logic program".
What to take from it: an encoding that cannot say "the text does not decide this" will decide it anyway.

## Isomorphism

Bench-Capon and Coenen (1992), "Isomorphism and legal knowledge based systems", _Artificial Intelligence and Law_, argue for keeping the formal rules in one-to-one correspondence with the sections they come from, so that the encoding can be traced to the source and kept up to date as the source is amended.
Bears on **M1** (the paraphrase replaces the text) and **D3** (stale references), and bears on why L4 encodings keep each rule's source words beside it with `@ref`.

## Logic applied to drafting

Allen (1957), "Symbolic logic: a razor-edged tool for drafting and interpreting legal documents", _Yale Law Journal_, is the early statement that logic can be put to work on drafting and interpretation, not only on the analysis of cases.
Bears on **S2** and **S4**.

## Jural relations and deontic logic

Hohfeld (1913), "Some fundamental legal conceptions as applied in judicial reasoning", _Yale Law Journal_, separates right, privilege, power and immunity from their correlatives and opposites.
It is the reason to ask, of every "may", whether it is an eligibility, a permission, a power or an immunity (**F3**).
Von Wright (1951), "Deontic logic", _Mind_, began the modern logic of obligation and permission, and Anderson (1958), "A reduction of deontic logic to alethic modal logic", _Mind_, showed how to define obligation from a violation constant, an idea similar to a `BREACH` outcome.
Chisholm (1963), "Contrary-to-duty imperatives and deontic logic", _Analysis_, is the standard reference for the difficulty in **F4**.
Meyer's "A different approach to deontic logic: deontic logic viewed as a variant of dynamic logic" (_Notre Dame Journal of Formal Logic_, doi:10.1305/ndjfl/1093637776) takes obligations to attach to actions, which is the line that separates a norm on an act from a norm on a state of affairs, the line **F1** and **F2** sit on.
McNamara (2006), "Deontic logic", in the _Handbook of the History of Logic_, is a survey.
Governatori (2015), "Thou shalt is not you will", in the proceedings of the International Conference on Artificial Intelligence and Law, presents a contrary-to-duty and derived-permission paradox and argues that temporal logic may not suit real-life norms.

## Contracts as processes

Hvitved (2012), _Contract Formalisation and Modular Implementation of Domain-Specific Languages_ (PhD thesis, University of Copenhagen), introduces the Contract Specification Language, a contract language built from obligations, fulfilment, choice, conjunction, disjunction and deadlines, which is the closest relative of L4's contract constructs.
In L4 a duty is a value that is exercised by running a trace, and is not compared with `EQUALS` (`reference/regulative/DEONTIC` in the L4 documentation).

## Exceptions and defaults

Merigoux, Chataing and Protzenko (2021), "Catala: a programming language for the law", _Proceedings of the ACM on Programming Languages_, builds exceptions into its core as default rules.
The point for review is the question it forces: where does this formalization say that one rule gives way to another (**S3**)?

## The history, and why expert systems faded

Bench-Capon and colleagues (2012), "A history of AI and Law in 50 papers: 25 years of the international conference on AI and Law", _Artificial Intelligence and Law_, is the survey to read first.
Leith (2016), "The rise and fall of the legal expert system", _International Review of Law, Computers & Technology_, looks back at why the legal expert system did not last.

## What repeats

Three things recur across the work listed above and are worth saying out loud in a review.

1. **The encoder's reading is mistaken for the law's.** The remedy is the same each time: keep the source's words beside the rule, record each place the text allows two readings, and test the two against each other (**M1**, **M2**).
2. **Fluency is mistaken for fidelity.** A rule that reads well, a theorem that checks, or a model that agrees is evidence of something, and the reviewer's job is to say what (**M3**, **M6**).
3. **What the formalization cannot answer is hidden.** Absent facts, open standards and norms with no addressee get a default, a boolean or an invented actor (**C1**, **C3**, **F1**).
