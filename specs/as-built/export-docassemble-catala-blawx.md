# Exports to docassemble, Catala and Blawx

Checked against `unstable` 3e958e4345 on 2026-12-30: its code and fixtures, and runs of its `l4`.
`main` (release 1.7.126) has no `l4 export`; #1202 asks for parts 1 and 3 there.
What all exports share, such as the command and the report, is in [exports](exports.md), and must be there first.
A rule says what is right, and "Ours" under it says where our build does otherwise.
That is silent, with exit status 0, and filed in legalese/l4-ide as #1622 (docassemble), #1623 (Catala) or #1626 (Blawx), unless it names another issue, or says "loud" for a refusal.

The example of all three parts:

```l4
DECLARE Tenancy HAS
  `is a home` IS A BOOLEAN
  months IS A NUMBER

@ref Tenancy Act s 8
@export
GIVEN t IS A Tenancy
GIVETH A BOOLEAN
`notice is good` t MEANS t's `is a home` AND t's months AT LEAST 2
```

What holds for all three:

- A1. An operator, or a rule of `prelude` or `daydate`, is known by where it is defined, and not by its name.
  Ours takes the file's own `__OR__` for the built-in one, and docassemble says yes where L4 says `FALSE` (#1142).
  It takes a rule of any other `IMPORT` for the standard one if it is called `any`, `all`, `Date` or `YMD` (docassemble), or `sum`, `count`, `maximum` or `minimum` (Blawx).
- A2. A refusal names all faults in one run.
  Two names that become one in the other language are refused: `the fee` and `the-fee`; a value `other` in two choices (Catala, Blawx); a type `Status` and a field `status`, or `age` in two records (Blawx).
- A3. `Date 10 0 2026` is 10 December 2025, as ours writes it.
  L4 itself says 10 January 2026, a fault (#1625).

## Part 1: docassemble, an interview

docassemble asks somebody questions in a browser, and only those that it needs.
From the example it asks "is a home" and, only after a yes, "months".
It ends with "notice is good: Holds" or "Fails", and "Tenancy Act s 8" below.

### The rules

- D1. A name that already means something in docassemble gets a `_`, in the code and not on the screen.
  Otherwise that meaning counts as a yes: a rule called `Today` "Holds", and nothing is asked.
  Such are Python's words and built-ins (`class`, `all`), what `docassemble.base.util` exports (`today`), and for a field also what every `DAObject` has (`alternative`).
- D2. Names, `@desc` and `@ref` are shown as the L4 file has them, although docassemble runs what stands in `${ }` or `<% %>`, and obeys a line that begins with `%` or `##`.
  Ours writes `${'${'}` for `${`, and the others in the same way; a backslash does not help.
- D3. One rule is asked: that with `@export default`, or else the first.
  Ours does not say that nobody is asked the others.
- D4. Each input, one of a section too, and each field of a record is one question: its name, with its `@desc` as help.
  A choice offers its values, and asks for their fields afterwards.
  The question must say whose field it is: ours asks "age" twice for `buyer` and `seller`, both a `Person`, without the `@desc` of `buyer`, and "age" for each item of a list.
- D5. A fact is asked once, when the answer needs it, in the order of the L4 text.
- D6. A rule `a IMPLIES b` asks `a` first and ends in "Complies", "InBreach" or "NotApplicable" (L4 says `TRUE`).
  Within another rule it is yes or no; ours refuses that for an `@export` rule (loud).
- D7. An input or field may be a `MAYBE`, but only of a yes/no, number, date or text: the user may say that there is none.
  For a text that is an empty box, so `JUST ""` cannot be answered.
- D8. A list of records is gathered for `all` and `any` only: "is there another one?" until a no, then the fields that the answer needs.
- D9. The answer is a yes/no, number, date, text, or choice without fields.
  Ours refuses only `MAYBE`; a record, a list or `circle 2` ends in a name, such as "circle".
- D10. A rule without inputs keeps its name, and the `@ref` of each rule that decided is on the last screen.
  Ours writes a rule with inputs out where it is called, loses its `@ref` (#1493), and refuses it if it has a `WHERE` (loud).
- D11. Dates can be compared, written (`Date`, `YMD`), taken apart, and moved by whole years.
  Ours also writes `signed PLUS 30` and `paid MINUS signed GREATER THAN 30`, and the interview stops.
- D12. `EQUALS` compares whole values, or is refused.
  For ours two records or two lists are never equal, and `circle 1` equals `circle 2`.
- D13. Numbers are floats, which the report says (`DA-FLOAT`): `price TIMES 1.1 AT MOST 3.3` fails at 3.
- D14. Refused: recursion, `sum`, `count`, `ROUND`, a `CONSIDER` of a number, `WITH` for an input, types and rules of an `IMPORT` (but see D8 and D11); a list of numbers, a record or list in the records of a list, a record as an input of a section.
  A `REFUSE` or a contract rule too; in a rule that is not asked, left out with a blocking note.
- D15. A page lists all questions and answers; the `@desc` of a type or rule explains its name in the text; a file `NAME.letter.md` beside the L4 file becomes a letter at the end.
- D16. `--package DIR` writes a package that docassemble can install.

### Who decided, needs, tests

Meng ruled R1 to R11 of the record on 2026-08-16; D2, D4 to D7, D10, D13 and D16 rest on them.
There a question has only the field's name, and a `WHERE` rule with inputs is a Python function.
On 2026-08-18 he ruled that no plan of ours orders the questions; the other rules name nobody.
It needs nothing else.

docassemble was not run; a small reader of our own, with its date class, gave L4's answers on random files.
`roundtrip_check.py`, beside the examples, drives docassemble itself.

Self-contained: `jl4/examples/docassemble/`, with `expected/` and `not-ok/`, but for `assume-via-fn` and `not-ok/seam-ref-via-fn`.
`computed-and-shadow` tests D1, `defaults` and `citations` D2, `review-checklist`, `citations` and `notice-letter` D15.
`expected/` has our ids and comments: compare what is asked and answered.
Record: [DOCASSEMBLE-EXPORT-SPEC](../done/DOCASSEMBLE-EXPORT-SPEC.md) §8.

## Part 2: Catala

A Catala file is law and program in one: a rule, and its exceptions.

```catala
scope NoticeIsGood:
  rule notice_is_good
    under condition
      (if t.is_a_home then (t.months >= 2.0) else false)
    consequence fulfilled
```

### The rules

- C1. A name that is a word of Catala's, such as `rule`, gets a `_`; a line of L4 text that begins with `>`, an order to Catala, gets a `\` before it.
  A record `Date`, `Number` or `Boolean`, or a value `Present` or `Absent`, needs one too: Catala refuses ours.
- C2. Catala works out both sides of `AND` and `OR`, each `let`, and each input of a call, needed or not.
  So `AND` and `OR` are written with `if`, and a `WHERE`, or an input that can stop, where it is used.
  Ours writes a `let`, and this stops in Catala when there are no partners:

  ```l4
  IF partners EQUALS 0 THEN 0 ELSE share
  WHERE share MEANS profit DIVIDED BY partners
  ```

- C3. An `@export` rule is a scope, under its `@ref`; its inputs, and those of a section that it reads, are the scope's.
  Every other rule that it calls, imported ones too, is a function.
  A function may not call an `@export` rule or read an input of a section: refused.
  Ours leaves out the `@ref` of a function, and the `@desc` of every input (#1493).
- C4. `UNLESS`, `BRANCH`, `IF` and a `CONSIDER` of a number, where they are the whole of a rule, become a rule with exceptions, with tests that call the scope on each side of each limit.
  Where they cannot be made, and with `--boolean-only`, it is written with `if`, and a message says so, but not from ours if a `WHERE` is the cause (#1623).
  Catala works out exceptions first, so ours stops where an `UNLESS` calls a rule that divides by zero, and L4 says `FALSE` (#1229).
- C5. Each `#EVAL` and `#ASSERT` is a test with L4's answer; a message names one that cannot be.
  Ours expects `{"radius":"2"}` for `circle 2`, and Catala says `{"Circle":"2"}`.
- C6. Numbers are exact, and a `MAYBE` is `optional`.
  Every input must be given.
- C7. Catala has no text.
  An input or field of text that no rule reads is left out, with a message; every other use is refused, `EQUALS` of records with such a field too.
- C8. Dates can be compared and written: `YMD` stops at 31 February, and `Date` makes it 2 or 3 March.
- C9. Of the list functions, `map`, `filter`, `any`, `all`, `and`, `or`, `sum`, `product`, `count`, `null`, `elem`, `append`, `max`, `min`, `foldl` and `fromMaybe` are taken; others, such as `maximum`, are refused.
- C10. Refused: `REFUSE`, a contract rule, recursion, `MODULO`, `ROUND`, `WITH` for an input, a `WHERE` rule with inputs, a rule without `GIVETH`, a value with two fields, two records of one name.
- C11. Catala accepts what is written, but refuses this from ours:
  - a computed field (`age IS A NUMBER MEANS …`);
  - days added to a date, or one date minus another;
  - `Date` in an `#EVAL` and in no rule;
  - two rules of one name in two sections;
  - a type with only a name (#1493).

### Who decided, needs, tests

Meng ruled on 2026-08-16 R1 to R11 of the record, on which all but C1, C2 and C11 rest; of C4 "Mode B, with extra testing to harden"; much of its tests is "decided by Claude, pending Meng's review" (§8.4).
C4's tests need `main`'s `l4 coverage` and z3.

Catala 1.2.1 agreed with L4 on all examples and random files; CI has 1.3.0.
Self-contained: `jl4/examples/catala/`, with `expected/` and `not-ok/`, but for `export-chain`.
Record: [CATALA-EXPORT-SPEC](../todo/CATALA-EXPORT-SPEC.md) §8.

## Part 3: Blawx, both ways

Blawx shows rules as blocks, and s(CASP), a logic language, answers and explains.

```prolog
according_to(sec_1_section,notice_is_good,T) :- tenancy(T),
is_a_home(T),
months(T,Months),
blawx_comparison(Months,gte,2).
```

### The export

- X1. A name that Prolog owns gets another form, or is refused; otherwise its rule has no model.
  Ours refuses only a few, such as `true`.
  With a field `length`, `l's signed AND l's length GREATER THAN 7` has none where L4 says `TRUE`; `member`, `number`, `integer`, `atom`, `call`, `halt` and `assert` can do the same.
  A name that ends in `_1` gets an `x`, because Blawx's editor would change it.
- X2. The file is YAML: a `blawx.ruledoc` with the text, numbered by section; a `blawx.workspace` called `root_section` with the declarations, and one for each section (`sec_1_section`); and a `blawx.blawxtest` for each `#EVAL`.
  Each workspace and test has its blocks, in XML, and the s(CASP) that Blawx itself makes of them; `a.pl` has that of all workspaces.
- X3. A record is a category, a field an attribute, a value of a choice an object, a rule a relation with its answer last.
- X4. "No model" means that the answer is `FALSE`, or a fact is missing, or L4 stops; Blawx does not say which.
  Ours has none either where a call has an input that stops and is not needed: `safe (n DIVIDED BY d) d`, where `safe` looks at `d` first (#1626).
- X5. `NOT` is "shown to be false" (`-p`), and never "not shown", which would make a missing fact a yes.
  For `NOT` of a rule, the export writes when that rule is false, or refuses.
  Ours leaves an item without a price out of a sum, so `total LESS THAN 100` can be a yes (#1379).
- X6. Each `#EVAL` is a test, without L4's answer.
  Ours leaves out one that it cannot write (#1493).
- X7. `EQUALS` of two records is refused.
  Ours writes it for `circle 1` and `circle 2`, and they are equal (#1622).
- X8. Of the list functions, only `sum`, `count`, `maximum` and `minimum` are taken, also of a `map`.
- X9. Refused:
  - dates, `MAYBE`, `MODULO`, a fraction, text as input, field or answer;
  - a yes/no as an input of its own; an input of a section that is not about a record; `WITH` for an input;
  - `EQUALS` of two yes/no fields; a `CONSIDER` that reads a field;
  - recursion but down a list; types and rules of an `IMPORT` (but see X8); `REFUSE`; a contract rule.
- X10. An `@export` rule is a section, whose text is the description of its `@export`, or else its `@ref`; most signs outside ASCII are refused.
  Ours does not say that it leaves out an `@ref` beside a description, the `@ref` of every other rule, and the `@desc` of an input or field (#1493).

### The import

- X11. `l4 import blawx` takes yes/no, number and category attributes, relations between categories, and rules that conclude a yes, also one that overrules another.
  All objects become one record `Object`, and each fact a `MAYBE` field.
- X12. A missing fact is `FALSE` there, as in Blawx's `not`; the L4 that was exported stops.
- X13. Refused: a rule that gives a number, arithmetic, lists, dates.
  A test that cannot be carried is left out, with a warning; only one whose facts are all yes can.
- X14. What the export wrote within X11 comes back as rules that answer the same, but cannot be exported again: they have no `@export`, and X9 refuses what reads their `MAYBE` fields.
  Ours refuses each file with `NOT` over a yes/no field (#1380), or with a field `name` (#1626), and calls it a bug (loud).

### Who decided, needs, tests

Meng ruled on 2026-08-18 R1 to R14 of the record, on which this part rests, and accepted on 2026-12-26 how X5 treats rules (#1177, which #1202 still calls open).
Build the middle layer first: rules as clauses, before any Blawx; the ten constraints of [RELATIONAL-M1-BRIEF](../todo/RELATIONAL-M1-BRIEF.md) hold.

Blawx was not run; s(CASP) agreed with L4 on 16 of the 18 examples (`etc/blawx-tier1-harness.py`) and on random files.
Self-contained: `jl4/examples/blawx/`, with `expected/`, `imported/` and `not-ok/`, but for `alcohol` and `antisocial` (each has a `-twin` that is), and `jl4/examples/relational/`, but for `assumed-nullary` and `field-opening`.
Record: [BLAWX-EXPORT-SPEC](../todo/BLAWX-EXPORT-SPEC.md) §8.
