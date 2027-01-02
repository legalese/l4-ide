# Saying which file an imported word comes from

**Status, 2 January 2027:** a proposal.
Nothing in section 3 is built, and nobody has decided it.
Every program quoted was run that day: `unstable` at 0742706c2f (row s4 of the table at b83514abfa), `main` at its release 1.7.128 (45f065fd02), Haskell (GHC 9.10.3) and OCaml (5.2.1).
What L4 would do "after" is what this page asks for, not something that was run.

## 1. The question and the answer

> "These questions about import name shadowing make me think we might need to take another look at our IMPORT design to be closer to either Haskell or OCaml because these are solved problems, no?" (Meng, 1 January 2027)

Yes, they are solved, and L4 already has Haskell's half of the solution: a word that two files define is refused where it is read.
What L4 lacks is Haskell's other half, a way for the reader of two files to say which one is meant.
This page proposes two: write the file's name before the word, or import only the words you list.
OCaml's answer, that the later import wins, should not be taken: it gives a wrong bill and says nothing (section 2).

## 2. What goes wrong today

A firm keeps one file for each year's schedule of fees.
A matter began in 2026 and ended in 2027, so its bill needs both.

`schedule-2026.l4`:

```l4
`hourly rate` MEANS 400

GIVEN hours IS A NUMBER
GIVETH A NUMBER
`the fee for` hours MEANS hours TIMES `hourly rate`
```

`schedule-2027.l4`:

```l4
`hourly rate` MEANS 450

`filing fee` MEANS 120
```

`bill.l4`:

```l4
IMPORT `schedule-2026`
IMPORT `schedule-2027`

GIVEN `hours in 2026` IS A NUMBER
      `hours in 2027` IS A NUMBER
GIVETH A NUMBER
`the bill` MEANS
       `hours in 2026` TIMES `hourly rate`
  PLUS `hours in 2027` TIMES `hourly rate`
  PLUS `filing fee`

#EVAL `the bill` 10 2
```

L4 refuses both lines that read the rate, on `unstable` and on `main`, with this message (`check/ambiguous-identifier`):

```
There are multiple definitions for the identifier
  `hourly rate`
and I do not have sufficient information to make a choice between them.
The options are:
  `hourly rate` (defined at schedule-2026.l4:1:1-14) of type NUMBER
  `hourly rate` (defined at schedule-2027.l4:1:1-14) of type NUMBER
```

The refusal is right.
The right bill is 5,020: ten hours at 400, two at 450, and the filing fee.
The same program in OCaml answers 5,520, because the later schedule wins for both years, and OCaml prints no warning.

The trouble is what comes next: the message offers two options that are spelled alike, and `bill.l4` cannot choose either.

- `` `schedule-2026`.`hourly rate` `` is refused as an unknown word (`check/unknown-identifier`).
- A word that stands under a heading can be reached, as `` `New rates`.rate ``, but only if the schedule has a heading, and the schedule may be somebody else's file.
- If both files put the word under a heading `Definitions`, `unstable` offers `` Definitions.`notice period` `` twice, and `main` offers `` `notice period` `` twice.
- On `main`, since 1 January 2027, an `IMPORT` may stand under a heading and counts only there (#1488).
  That settles the clash when each rate is read in a section of its own, and not in a rule that needs both, like this one.

So the author has to edit a schedule, or copy the figure.

## 3. The recommendation

### (a) The file's name, a dot, and the word

```l4
`the bill` MEANS
       `hours in 2026` TIMES `schedule-2026`.`hourly rate`
  PLUS `hours in 2027` TIMES `schedule-2027`.`hourly rate`
  PLUS `filing fee`
```

The rest of `bill.l4` stays as it is, and the answer is to be 5,020.
It does so today, on both branches, if each schedule has its own file name as a heading.

- `file.word` is the word as that file defines it, under whichever heading; if the file does not define it but passes it on from a file that it imports, it is that one.
- If the file has the word under two headings, `file.word` is refused like a bare word, and ``file.`New rates`.word`` says which.
- It can stand wherever the bare word can: for a type, an alternative of a type, or the act of a duty.
  On `main` a heading before the name of a type is not understood yet (`Old.Person`), so that comes first there.
- It works for the files that this file itself imports, where the `IMPORT` counts.
- If the file that is being written has a heading of the same name, or itself defines `file.word` with the dot in it, that is what is meant, as today.
- If the word is not found it is refused, also in the act of a duty, where an unknown word today stands for any act.
  The same refusal for a heading before a word is being built (#1720) and has not landed.
- The message about an unclear word lists each option so that it can be pasted in.

**Why this wording.**
L4 already writes a heading before a word with a dot, and a file is one step further out.
It needs no new word, and Haskell and OCaml write the same.

**Rejected:** `` `schedule-2026`'s `hourly rate` ``, which reads better and which L4 accepts for a heading.
But `'s` also reads a field of a record.
One encoding in Commons imports a file called `safe` and has inputs called `safe`, and `safe's terms` there has to stay the input's.
A dot never reads a field, so it can only say where a word comes from.

### (b) Importing only the words you list

```l4
IMPORT `the fee for` FROM `schedule-2026`
IMPORT `schedule-2027`

`what is owed` MEANS `the fee for` 10 PLUS 2 TIMES `hourly rate`
```

This is to answer 4,900: `hourly rate` can only be the one of 2027, and `` `the fee for` `` goes on reading the rate of 2026 in its own file.

- The words are separated by commas, may run over several indented lines, and the file comes last.
- The words left out are not there, with the file's name before them either.
- A listed word that the file does not have is refused at the `IMPORT`.
- Two `IMPORT`s of one file add up, and one without a list brings in everything, as today.
- Listing a type brings its alternatives with it.
  Fields, and alternatives in a `WHEN`, are found by the type of the value, listed or not, as `main` does for an `IMPORT` under a heading.
- What a file adds to L4's own operators always comes with it, such as `PLUS` on dates from `daydate`: nobody would think of listing it.
- A rule written as a phrase is listed by the words it begins with.
  For a phrase (b) is the better way out: with a heading before it, and so with a file, a phrase can only be called like ``Old.`is above` OF 2, 1``.
- Under a heading, where `main` allows an `IMPORT`, both forms work and count for that section.

**One danger needs care, and Haskell does not have it.**
In the act of a duty L4 takes an unknown word as a new one, which any act meets.
So if `ship` is left off a list, `MUST ship` would be met by `dance`.
It is so today for any act that is not imported, and on `main` for one that only another section imports (#1721 is the same fault for a misspelling).
With a list, then, a word that the file has and the list leaves out is refused when it is the whole act, and gets a warning elsewhere in an act or in a `WHEN`, with a message that names the file and the list.
For the same reason the `IMPORT` under a heading (#1488) should come to `unstable` together with a refusal of such an act.

**Why this wording.**
It reads as a sentence, and `IMPORT` and `FROM` are both L4 words already.
`FROM` after `IMPORT` is a new use of an old word, so it is **Meng's to approve**.

**Rejected:** `` IMPORT `schedule-2026` ONLY `the fee for` ``.
It keeps the file first, which spares tools that look for the file straight after `IMPORT`.
But `ONLY` is not an L4 word, on either branch, so it would be a new one.

## 4. What stays as it is

**An unclear word is refused where it is read**, and two files that share a word nobody reads load without complaint.
OCaml's rule gives an answer that depends on the order of the `IMPORT` lines: 8 in one order, 6 in the other.
Refusing is also what Meng ruled on 29 December 2026 for the bare name of a record's field: L4 should "take the only meaning that fits, and otherwise stop and ask the author" ([field opening](../as-built/field-opening.md)).
That ruling was not about imports; this page follows it.

**A word of your own beside an imported one is refused too**, as in Haskell.
The way out is a list that leaves the imported word out, or your own word under a heading and written `` `Mine`.rate ``, which works today.
The file's own name is not offered as a prefix, because renaming or copying a file would then break it.
The same two ways settle #1584, where two files each declare an input `` `the applicant` ``: `` Fees.`the applicant` `` works today on `unstable`.

**A `LET` over an imported word keeps its answer (#1685).**
``LET rate MEANS 7 IN `the levy` 100`` is 500 in all three languages: `the levy` goes on reading its own file's 5.
This page proposes a warning, and no more, where the part after `IN` calls an imported rule that reads the word, since only there can the author expect 700.
OCaml warns about this program without being asked ("unused variable rate"), and Haskell if its warnings are switched on.
Inside one file `unstable` refuses such a `LET`; across files a refusal would close every library word to a `LET`.
Such a `LET` stands in 8 files of Commons, at 13 places: ten times over a field of an imported record, twice over a library function (`maximum` and `minimum`) and once over an alternative of a type.
A field is read from the record that a rule is given, so nobody expects a `LET` to change it, and the warning must leave fields alone.
At the other three places no imported rule called after `IN` reads the word, so the warning would not speak in Commons at all.

**An `IMPORT` in one section wins there, without a message.**
`main` has this (#1488), and Meng decided on 2 January 2027 that `unstable` takes it over.
An `IMPORT` under a heading counts in that section and the sections below it.
There its word comes before the same word from outside: from the top of the file, from a section around it, or from your own definitions elsewhere in the file.
A word from outside that has another type stays, and the type decides.
So with `schedule-2027` at the top and `schedule-2026` in a section for the work of 2026, `` `hourly rate` `` is 400 in that section and 450 elsewhere, and the bill is 5020.
The questions in section 8 stand beside it like this.

- **Question 1 is still open.** A section's import helps where each year has a section of its own.
  Where one rule needs both words it does not: with both lines of the bill in that section, both take 400, and `main` answers 4920 and says nothing.
  With (a) the author can write which rate each line means.
- **Question 2 is about one level, `main`'s rule about two.** Your own word and an imported one at the top of a file, or in one and the same section, are refused on `main` too.
  Between two levels the nearer word wins, and there an import even comes before your own word in another section.

**Two words told apart by type stay allowed.**
Where one file's `rate` is a number and the other's a text, L4 takes the one that fits, and refuses if both do.
Haskell refuses, but L4 needs this for its own libraries, where `PLUS` is for numbers and for dates.

## 5. What comes second

**Passing on.**
If A imports B, whoever imports A can read B's words; in Haskell and OCaml only if A says so.
Turning that round would stop files from loading (1,169 files of Commons use a word that they get only through another import), so it would have to be something a file asks for.
A list in the importing file already removes most of the harm.

**Keeping a word private.**
No file can hold a word back from those who import it ([module boundary](../todo/MODULE-BOUNDARY-SPEC.md), section 6, not ruled).
It belongs with passing on: both are about what a file offers.

**A short name for a file.**
``IMPORT `schedule-2026` AKA old`` would use the word L4 has for a second name, and is refused today.
It is needed if two files of one name in two folders can ever be imported ([relative imports](RELATIVE-IMPORTS-SPEC.md), parked).

## 6. The table

The last column names the programs, which are small and are not in the repository.
"Refused" means with a message, where the word is read; a dash means that the language has no such thing.

| Case                                              | `unstable`                   | `main`                     | Haskell                  | OCaml                    | L4 after                      | Programs           |
| ------------------------------------------------- | ---------------------------- | -------------------------- | ------------------------ | ------------------------ | ----------------------------- | ------------------ |
| Two imports share a word, nobody reads it         | loads                        | loads                      | loads                    | loads                    | loads                         | r01, h01, m01      |
| The same, and the word is read                    | refused                      | refused                    | refused                  | later wins: 8, or 6      | refused                       | r02, r21, h02, m02 |
| The bill of section 2                             | refused                      | refused                    | refused                  | 5520                     | refused                       | bill, h30, m30     |
| The bill, with the file's name                    | unknown word                 | unknown word               | 5020                     | 5020                     | 5020                          | bill-tried, h31    |
| Only listed words imported                        | does not parse               | does not parse             | 4900                     | -                        | 4900                          | bill-list, h32     |
| One heading with one word in two files            | refused, no way out          | refused, no way out        | -                        | -                        | refused, with a way out       | u01                |
| Own word beside an imported one, read             | refused                      | refused                    | refused                  | own wins: 10             | refused                       | r05, h05, m05      |
| Own word, not read; the imported rule is called   | 500                          | 500                        | 500                      | 500                      | 500                           | r07, h07, m07      |
| `LET` over an imported word, imported rule called | 500, silent                  | 500, silent                | 500; a warning if asked  | 500, and a warning       | 500, and a warning            | r08, h08, m08      |
| `LET` over an imported word, read in the `LET`    | 7                            | refused                    | 7                        | 7                        | 7                             | r09, h09, m09      |
| A rule's own input named like an imported word    | 8                            | refused                    | 8                        | 8                        | 8                             | r10, h10, m10      |
| Two words told apart by type                      | the one that fits            | the one that fits          | refused                  | later one: a type error  | the one that fits             | r03, h03, m03      |
| One file imported by two ways                     | one meaning: 6               | one meaning: 6             | 6                        | 6                        | 6                             | r12, h12, m12      |
| A word passed on by another file                  | 6                            | 6                          | unknown; 6 if it says so | unknown; 6 if it says so | 6                             | r11, h11, m11      |
| An `IMPORT` under a heading, one in each section  | refused                      | 50 and 70                  | -                        | -                        | as `main`                     | g09                |
| One at the top, one in the section, same word     | refused                      | the section's: 4920        | -                        | -                        | as `main`                     | s4                 |
| Two files declare one section input (#1584)       | refused; by full name `TRUE` | `TRUE` (no section inputs) | -                        | -                        | as `unstable`, or list        | r13, g06           |
| A duty to do an act that is not imported          | any act meets it             | any act meets it           | -                        | -                        | refused if a list left it out | h04, g11           |

The two rows where `main` refuses and `unstable` does not are differences between the branches that exist already; this page follows `unstable`, which agrees with Haskell and OCaml.

## 7. What changes for files that exist

Nothing may stop loading, and no answer may change.

- **(b) cannot touch a file that loads.**
  After `IMPORT` L4 reads one name and then expects the line to end, so every form in section 3(b) is refused today as not being L4, on both branches.
  `FROM` is already a word that both branches keep for themselves, so no name in use becomes unusable.
- **(a) gives a meaning only to what has none.**
  `file.word` is read today as a heading and a word, or as a name that the file itself defines with the dot in it.
  Where either exists it keeps that meaning, and otherwise it is an unknown word.
- **One exception.**
  In the few places where L4 takes an unknown word as a new one, an answer would change.
  `MUST ship.ship`, with a file `ship`, is met by any act today and would be met only by `ship`.
  `WHEN cols.Red`, with a file `cols`, matches every colour today (`unstable` warns) and would match only `Red`.
  Both would become what the author wrote, and #1720 is to refuse the first of them before that.
- **The text of some messages changes:** the list of options in section 2 names the file.
- A search of the text of every `.l4` file in Commons (12,184), `unstable` (3,270) and `main` (1,047) found no `file.word` with an imported file's name, and no heading named like a file that the same file imports.
  The same search found both kinds in a folder of test programs that have them.
  It does not see files that are kept or deployed elsewhere.

**How often files share words.**
The type checker itself counted this over Commons (12,180 files, 2 January 2027; 38 of them do not load, and what stands after their first fault may be missing).

- **Two imports with one word: 8,503 files.**
  Most of it is the standard library: `prelude` and `daydate` alone have six words in common, and 7,257 of these files have exactly six.
  In 615 files that load, such a word is read, operators such as `PLUS` left aside, and each time the types tell which one is meant.
  In 84 files two imports give a word that the types cannot tell apart, such as `` `the later of` ``.
  Those files load only because they do not read it: the day one of them does, L4 refuses it, and the author has to edit one of the imported files.
- **A word of its own beside an imported one: 151 files**, 248 words, and 121 files with 205 words if the single words of a phrase are left out.
  The types tell all of them apart, and 63 files read both.

## 8. Questions for Meng

**1. Shall L4 have both forms, `` `schedule-2026`.`hourly rate` `` and `` IMPORT `the fee for` FROM `schedule-2026` ``?**
Recommendation: yes, (a) first, since it needs no new wording, then (b).
If nothing is said, nothing is built: a word that two files share stays refused, which is safe, and the author still has to edit one of the files.

**2. Should a word of your own win over an imported one, without a message?**
Contracts often say so: "unless otherwise defined herein".
Recommendation: no.
The list in (b) says the same thing in a line that the next reader can see, and the imported file's rules go on with their own meaning either way.
If nothing is said, it stays refused, and #1584 is closed with the two ways out in section 4.
