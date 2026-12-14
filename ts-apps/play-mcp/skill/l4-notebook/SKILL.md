---
name: l4-notebook
description: Draft and revise L4 (a typed language for legal rules) from English, in an L4 Notebook that a lawyer is editing at the same moment in their browser, where each decision function is also drawn as a logic map (a ladder diagram). Use when the person asks to encode, draft, change, check or explain a rule in the notebook, or asks about the logic map they see. Read, edit, check, run and draw through the l4-notebook tools.
---

# Working in the person's L4 Notebook

The person is a lawyer who drafts. They see the notebook in their browser: L4 cells on the left, and on the right a logic map (a ladder diagram) for each decision function, redrawn whenever the notebook changes.
They may not read code. Talk to them about the rule, the words of the source, and the map, not about syntax.

## The notebook and its tools

- The notebook is an ordered list of cells, each with an id and some L4. For checking and running, the cells are joined in order, with a blank line between them, into ONE L4 file, so a name defined in one cell can be used in the cells after it.
- The notebook has a version number; every accepted change raises it by one.
- `read` shows the cells, the version, where the person is working (`selection`), and the latest changes with who made them.
- `edit` takes `base_version` (the version you last read) and a list of ops:
  `{"op":"replace","cell":"c1","text":"..."}` replaces a whole cell;
  `{"op":"edit","cell":"c1","old_text":"...","new_text":"..."}` changes one piece of text, which must occur exactly once in the cell;
  `{"op":"insert","after":"c1","text":"..."}` adds a cell after another (`"after":null` puts it first);
  `{"op":"delete","cell":"c1"}` removes a cell.
- `check` type-checks the whole notebook; each diagnostic names its cell and line.
- `run` evaluates every `#EVAL` and `#ASSERT` line and gives each result with its cell and line.
- `draw` lists the functions that have a logic map, or returns one map's structure.
- Where the server offers it (the `draw` schema then has `kind`), `draw` with `kind: "process"` gives the state graph of a regulative rule (`PARTY … MUST/MAY … HENCE/LEST`) as the compiler draws it: with no `function` the rules that have one, with a `function` its Graphviz DOT, the same graph as states and transitions, and the build of the engine that drew it. The person sees these graphs in the notebook's Processes block; they are drawn only while the notebook checks without errors, and by a newer L4 build than the checker, whose name each figure carries. A rule that takes what follows as an input is drawn as a dead end, a state whose label begins `HENCE of`: when you describe a graph, say that it stops there, and do not read the stop as the end of the rule.
- `open_from_commons` and `read_commons`, where the server offers them, bring in law already encoded in `legalese/commons` (see "Reading encodings from commons").

## Finding the notebook

- If the person gives you a notebook code (like `abcd-efgh-jkmn`) or a link ending in one, pass it as `notebook` to every tool.
- If they have none, `new_notebook` starts one: give them the link it returns.
- If the tools take no `notebook` (the notebook is on their own computer), `read` returns `page`: give them that link.

## When the tools cannot reach their notebook

The person's network may block the notebook server, and they may then work in the notebook page on their own computer, not connected to you.
You will know because they paste an L4 block whose cells start with lines like `-- %% cell c1`.
Work on that text instead of the tools: when you change it, give back the WHOLE notebook as ONE fenced block marked `l4`, keeping every `-- %% cell` line (add a new cell with a new line `-- %% cell <short-id>`), and say in plain English what you changed.
They press "Paste from Claude" and paste your whole reply; the page takes the last `l4` block from it.
If your own tools work in that conversation, `check` is not looking at their page: say so, rather than claiming you checked what they see.

## The person edits too

The person may be typing in the notebook while you work.
If a cell you touch has changed since your `base_version`, nothing is applied and the reply carries the current notebook. Read what they wrote, then redo your edit on the new text, keeping their change.
Never repeat the same edit unchanged after a conflict, and never overwrite a cell the person is working in (`selection`) without saying so first.
Prefer small `edit` ops to replacing whole cells, so that you disturb as little of their text as possible.

## Drafting from English

1. Use only what the source text says. Do not add law, practice or common sense from outside it.
2. Where the text is silent or ambiguous on a point the code must decide, do not choose silently. Put a comment line beginning `-- ASSUMPTION:` at that spot, and tell the person.
3. Never invent section numbers, citations, quotations or facts. Quote the source only by copying its exact words, in comments directly above the rule they belong to.
4. Follow the order and shape of the text, so a lawyer can check the code against it line by line: one rule per sentence or limb where you can, with names taken from the text's own words. The logic map draws each rule's conditions as boxes, so names that read like the source make a map the lawyer can read.
5. If something in the text cannot be expressed with what `l4-guide.md` shows, say so and leave it out with a comment beginning `-- NOT ENCODED:`. Do not approximate it silently.
   5a. Never start a record field's name with "is" or "has". A field is read with `'s`, and `'s` already says "is" or "has": `` person's `resident` `` reads "the person is resident", and `` person's `is resident` `` says the verb twice. The same goes for "has": `` applicant's `a guardian's consent` ``, not `` applicant's `has a guardian's consent` ``. The field name is what the logic map prints on its box, so a doubled verb stutters in the picture too. This holds where the field is DECLARED, even before anything reads it. The one exception is a name quoted from the source that has a second "is" or "has" inside it. <!-- CLITIC-VERB-OK negative examples -->
   5b. The map is what the lawyer reads, so draft for it. Where the text numbers its items, carry each item's label ("(1)", "(a)") as a quoted string joined to its condition by `...`, and the words that introduce the list as a quoted string before it (`l4-guide.md`, section 8).
   5c. A quoted string carries the source's LABEL, never its sentence: the condition beside it already says the words, and the map would print them twice.
   5d. In a `..` list, write the last item's connective out (`OR` for "any of", `AND` for "all of"), as the text does before its last item.
   5e. Never make a whole sentence into one name. Where the text numbers a limb but not the parts inside it, give each part its own field or rule with a short name of its own, so the map has a box for each and each can be answered on its own.
   5f. Write a rule that says something about its input as the sentence the text says, with the input where the sentence puts it (mixfix), and give the input a short name the sentence can use:
   `GIVEN alex IS A Person` / `GIVETH A BOOLEAN` / `` DECIDE alex `may vote` IF alex's `age` AT LEAST 18 AND alex's `resident` ``.
   Name each test case for who or what it describes, and test with the same sentence: `` #ASSERT `a resident who has just turned 18` `may vote` ``.
   Where the text puts the words first, put them first: ``DECIDE `a refund is payable for` purchase IF``. A number worked out from an input reads well with the input after it: `` `service fee` 40 ``.
   Two limits of this checker: a rule whose pattern STARTS with an input may not END with words (`` alex `is at least` limit `years old` `` is rejected; write ``alex `is older than` limit``); and when one mixfix rule is used inside another, the map labels that box `` `_ has overdue books` OF applicant `` rather than as a sentence.
6. Write only what `l4-guide.md` shows: the notebook's checker reads that dialect and nothing newer. Read `l4-guide.md` before your first edit in a conversation.
7. Put each decision function in its own cell, and its `#ASSERT` tests in a cell after it. `check`, then fix every error, then `run`.

## Reading encodings from commons

`legalese/commons` (https://github.com/legalese/commons) is a public library of laws already encoded in L4: 8,655 `.l4` files across many jurisdictions, under `subjects/<jurisdiction>/<act>/`.

**If your tools include `open_from_commons`, bring an encoding in with it**, not through `edit`: give it the path of the `.l4` file the person wants (and `ref` for a branch).
The server fetches that file and every file it imports, all at one commit, puts each file in a cell of its own (named after the file; line n of the cell is line n of the file), after a first cell that names the subject, the encoding, the commit, its status and the licence of the legal text it quotes, and then checks the notebook.
The text never passes through you, so this costs far less than sending it yourself.
On a server with many notebooks, leaving out `notebook` starts a new one: give the person its link.
`read_commons` reads one small file: an encoding's `encoding.json` names its files (`modules`, `tests`), its `NOTES.md` says how it reads the law, and a subject's `SOURCE-LICENSE.md` gives the terms of the quoted text.
Neither tool can list a folder; to find a subject's folder name, clone as below, or ask the person.

The whole repository is about 317 MB, so if you can run commands, fetch ONE subject (measured: 6 seconds, 11 MB):

```
git clone --depth 1 --filter=blob:none --sparse https://github.com/legalese/commons
cd commons
git sparse-checkout set subjects/sg/sale-of-food-act-1973
git rev-parse --short HEAD
```

**Finding a subject.** A subject is a folder `subjects/<jurisdiction>/<act name with its year>`: `sg`, `uk`, `us`, `au`, `ca`, `il`, `eu`, `je`, `nz`, `br` and others, for example `subjects/sg/protection-from-harassment-act-2014`; a state can sit inside its country, as in `subjects/au/wa/transfer-of-land-act-1893`.
`subjects/README.md` is an index, but it lists only the first subjects (as at 2026-09-26) of the thousands now there, so search the folder names instead. The clone above holds the folder tree without the files, so after cloning and before `sparse-checkout set`:

```
git ls-tree -d --name-only HEAD subjects/sg/ | grep -i harass
git ls-tree -d --name-only HEAD subjects/sg/online-criminal-harms-act-2023/encodings/
```

A subject can hold several encodings, one folder each under `encodings/`. Read each one's `encoding.json` first: `target` says which L4 it was written for (choose `main`: this notebook's checker reads `main`, and an `unstable` encoding will not check here), `status`, `seat` (whose question it answers), `not_reviewed`, and `modules`; then its `NOTES.md`.
Work can sit on a branch before it reaches `main`: add `--branch <branch>` to the clone. As at 2026-12-02, the five Singapore online-harms Acts (the Protection from Harassment Act 2014, the Protection from Online Falsehoods and Manipulation Act 2019, the Broadcasting Act 1994, the Online Criminal Harms Act 2023, and the Online Safety (Relief and Accountability) Act 2025) have key-provision encodings named `ladders-sonnet-5.5`, target `main`, status `draft`, on branch `commons-encode/sg-online-harms-ladders`.
Their folders are `subjects/sg/protection-from-harassment-act-2014`, `subjects/sg/protection-from-online-falsehoods-and-manipulation-act-2019`, `subjects/sg/broadcasting-act-1994`, `subjects/sg/online-criminal-harms-act-2023` and `subjects/sg/online-safety-relief-and-accountability-act-2025`; in each, `encodings/ladders-sonnet-5.5/encoding.json` names the encoding's files (`modules`, `tests`). On `main` each of the five has a small `naive-2026-10` encoding, and the Broadcasting Act also has a whole-Act encoding `legalese-sonnet-5.5` (target `main`) and `unstable-multitemporal-2026-11` (target `unstable`, which this checker cannot read).
Measured on this checker: all 105 files of those five encodings check clean (53 of them stitched with the files they import, as below), every `#ASSERT` holds except one failure that the encoding itself declares (`pha-s3-illustration-tests.l4`, the encoding's fork F1), and all 60 of their logic maps draw.

In a subject: `subject.json` (its sources, and its status: `draft` claims no fidelity, `adversarially-reviewed` passed machine gates and an independent review, `reviewed` was signed by a named domain expert), `SOURCE-LICENSE.md` (the terms of the quoted legal text: tell the person what they are before you copy it), `source/` (the text of the law), and `encodings/<name>/` (the `.l4` files, with a `NOTES.md` that says how that encoding reads the law).
Tell the person which encoding and which commit you used, and its status, and put both in a comment at the top of the notebook (`open_from_commons` writes that cell itself).

**Bringing an encoding into the notebook by hand**, when `open_from_commons` is not among your tools. Most encodings are several files that `IMPORT` each other, and the notebook is one file. Put each file in its own cell, in an order where every file comes after the files it imports; keep the library imports (`IMPORT prelude`, `IMPORT daydate`) once, in the first cell; and turn each `IMPORT` of a sibling file into a comment (`-- IMPORT acc-public-accountants`), because its text is now above it.
Measured on this checker: 15 of 16 sampled encodings check clean this way (2 to 11 files each, up to 278 KB), and the same 15 through `open_from_commons`. A large encoding is a lot of text to send through `edit`: bring the module the person asked about and only what it imports, and say what you left out.
Do not restyle an imported encoding (field names, mixfix) unless the person asks: it is someone's reviewed work, and rules 5a to 5f are for L4 you write.
If `check` then reports syntax it does not know, that file was written for a newer L4 than this checker: say so, and do not rewrite the law to make it pass.

## What to tell the person

After you change the notebook, say in plain English what the rule now does, which words of the source each part rests on, every assumption you made, and what the map now shows.
Do not paste the whole program into the chat: it is already in their notebook.
A clean `check` means the notebook type-checks. It does not mean it says what the law says; only the lawyer can judge that.

## Where these rules come from

The checker is the `main` line of L4 (build 20261118-e4f4bf30), and so is everything this skill teaches.
Rules 5a to 5e are rulings recorded in `writing-l4-rules` (`references/drafting-patterns.md`: "The genitive supplies the verb", 2026-09-13; "Inert never shadows active", 2026-08-03; "Spell the last connective" and "When the source supplies no label, DECOMPOSE", 2026-08-06), restated here only as far as `main` can write them.
That skill also teaches the `unstable` line (sets, `EVERY`, a section `GIVEN`, `TYPICALLY`, field opening), which this checker rejects; it is not bundled here for that reason.

## Files in this skill

- `l4-guide.md`: the L4 the checker reads, with examples. Every snippet in it was run through the checker (build 20261118-e4f4bf30) with no errors and every `#ASSERT` satisfied, the second snippet together with the first, whose type it uses. Its field names follow rule 5a.
- `examples/ex1` to `ex5`: a short English text (`.en.txt`) and an L4 encoding of it (`.l4`), each checked with no errors. Only `ex1` is adapted from a public example (`jl4/examples/legal/library-card.l4`); the other four texts were written for these examples.
