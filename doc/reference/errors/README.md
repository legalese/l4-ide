# Error messages

This page lists the messages L4 gives when a file does not parse, does not type-check or stops while it runs, and the warnings it gives about code that probably does not do what you meant. Each entry quotes the message, says what causes it and how to fix it. Search the page for a phrase from your message.

- An **error** stops the file: it is not checked further, and its `#EVAL` lines do not run.
- A **warning** does not stop anything. The file still runs, but the code it points at is likely to be wrong.
- A parse error shows the line and the column where L4 stopped reading, then `unexpected ...` and a list of what it expected. The mistake is often just before that point.

Coming from another language? The [Cheat sheet](../cheat-sheet.md) shows the L4 spelling of familiar constructs. The tutorial [Fix errors](../../tutorials/getting-started/debugging-type-errors.md) walks through the errors beginners meet most.

## Entries

**Layout and syntax**

- [Incorrect indentation](#incorrect-indentation)
- [A tab character](#a-tab-character)
- [A HENCE or LEST for a rule that already has one](#a-hence-or-lest-for-a-rule-that-already-has-one)
- [A HENCE or LEST that no rule can take](#a-hence-or-lest-that-no-rule-can-take)
- [UNTIL or EXPIRES in the wrong place](#until-or-expires-in-the-wrong-place)
- [A HENCE or a time that could belong to two lines](#a-hence-or-a-time-that-could-belong-to-two-lines)
- [IF without ELSE](#if-without-else)
- [Arguments on the lines below a function](#arguments-on-the-lines-below-a-function)
- [Calls in a row that read two ways](#calls-in-a-row-that-read-two-ways)
- [A call L4 cannot read](#a-call-l4-cannot-read)
- [Double equals sign](#double-equals-sign)
- [Curly quotes and dashes from a word processor](#curly-quotes-and-dashes-from-a-word-processor)
- [GIVEN at column 1 meant for the section](#given-at-column-1-meant-for-the-section)
- [A NOT with a connective on a deeper line](#a-not-with-a-connective-on-a-deeper-line)
- [A percent sign after the last input of a call](#a-percent-sign-after-the-last-input-of-a-call)
- [Arithmetic over several lines that the layout groups otherwise](#arithmetic-over-several-lines-that-the-layout-groups-otherwise)
- [LIST above bullets](#list-above-bullets)

**Types**

- [Pipes in sum types](#pipes-in-sum-types)
- [Bare positional payload in sum types](#bare-positional-payload-in-sum-types)
- [Branch type mismatch](#branch-type-mismatch)
- [Wrong number of inputs](#wrong-number-of-inputs)
- [Input of the wrong type](#input-of-the-wrong-type)
- [A rule that works for any type leaves a type out](#a-rule-that-works-for-any-type-leaves-a-type-out)
- [A rule with no types written, used inside one that works for any type](#a-rule-with-no-types-written-used-inside-one-that-works-for-any-type)
- [A name in an action that does not fit its slot](#a-name-in-an-action-that-does-not-fit-its-slot)
- [Two types with the same name](#two-types-with-the-same-name)
- [Several definitions with the same name](#several-definitions-with-the-same-name)

**Names and imports**

- [I could not find a definition for the identifier](#i-could-not-find-a-definition-for-the-identifier)
- [An input given twice in one WITH](#an-input-given-twice-in-one-with)
- [A LET over an input of a section](#a-let-over-an-input-of-a-section)
- [A LET over a definition of the file](#a-let-over-a-definition-of-the-file)
- [An input or a local name keeps a name that means something else too](#an-input-or-a-local-name-keeps-a-name-that-means-something-else-too)
- [Module not found](#module-not-found)
- [An IMPORT below a § heading](#import-under-heading)
- [A file passed over because of its capitals](#a-file-passed-over-because-of-its-capitals)
- [A folder in front of a module name](#import-folder-ignored)
- [Import cycle](#import-cycle)
- [An imported module has errors](#import-module-has-errors)

**Definitions and clauses**

- [A clause written like a rule with a word between its inputs](#a-clause-written-like-a-rule-with-a-word-between-its-inputs)
- [Clauses with more or fewer patterns than the GIVEN names](#clauses-with-more-or-fewer-patterns-than-the-given-names)
- [Multi-clause DECIDE does not cover all cases](#multi-clause-decide-does-not-cover-all-cases)
- [Clause that is never used](#clause-that-is-never-used)
- [An @export or @desc where nothing uses it](#an-export-or-desc-where-nothing-uses-it)
- [Annotation above a later clause](#annotation-above-a-later-clause)
- [A definition after clauses that is not another clause](#a-definition-after-clauses-that-is-not-another-clause)
- [Unknown annotation](#unknown-annotation)
- [Malformed annotation](#malformed-annotation)
- [Infinite loop detected](#infinite-loop-detected)
- [It took more than so many steps](#it-took-more-than-so-many-steps)
- [Not evaluated because the run stopped](#not-evaluated-because-the-run-stopped)

**Assumed terms and refusals**

- [ASSUME is being retired](#assume-is-being-retired)
- [TYPICALLY has been removed](#typically-has-been-removed)
- [WITHAL has been removed](#withal-has-been-removed)
- [Needed the value of an assumed term](#needed-the-value-of-an-assumed-term)
- [Refusal reported instead of a result](#refusal-reported-instead-of-a-result)

**Pattern matching**

- [Non-exhaustive pattern match](#non-exhaustive-pattern-match)
- [Redundant pattern match branch](#redundant-pattern-match-branch)
- [Non-exhaustive patterns at runtime](#non-exhaustive-patterns-at-runtime)
- [A field the value does not have](#a-field-the-value-does-not-have)

**Regulative rules**

- [#EVAL shows the rule instead of an outcome](#eval-shows-the-rule-instead-of-an-outcome)
- [A rule that starts itself again](#a-rule-that-starts-itself-again)
- [A LEST that can never be reached](#a-lest-that-can-never-be-reached)
- [Something that an ending drops](#something-that-an-ending-drops)
- [A time on an ending line](#a-time-on-an-ending-line)
- [A ban on the act that ends the part](#a-ban-on-the-act-that-ends-the-part)
- [An ending line that names no act](#an-ending-line-that-names-no-act)
- [A last day that is not a day](#a-last-day-that-is-not-a-day)
- [A duty due after the last day](#a-duty-due-after-the-last-day)
- [A ban that ends with its part](#a-ban-that-ends-with-its-part)
- [A contract that is left by an ROR](#a-contract-that-is-left-by-an-ror)
- [More obligations were open at once than the limit](#more-obligations-were-open-at-once-than-the-limit)
- [More failures were joined into one breach than the limit](#more-failures-were-joined-into-one-breach-than-the-limit)
- [The party or action of a WAITUNTIL](#the-party-or-action-of-a-waituntil)
- [Too many obligations](#eval-too-many-obligations)
- [A function named in an action](#a-function-named-in-an-action)
- [A name in an action refers to something in scope](#a-name-in-an-action-refers-to-something-in-scope)
- [EXACTLY is deprecated](#exactly-is-deprecated)

**Export**

- [An @export input that is a rule, not a value](#an-export-input-that-is-a-rule-not-a-value)
- [An @export that reads an ASSUME with no type](#an-export-that-reads-an-assume-with-no-type)
- [An @export of clauses with no GIVEN](#an-export-of-clauses-with-no-given)
- [An @export with an input or result that cannot be sent yet](#an-export-with-an-input-or-result-that-cannot-be-sent-yet)
- [An @export with an input that has no written type](#an-export-with-an-input-that-has-no-written-type)
- [An @export that reaches an ASSUME it cannot be given](#an-export-that-reaches-an-assume-it-cannot-be-given)

---

## Layout and syntax

L4 is layout-sensitive, like Python: indentation decides what belongs to what. Use spaces, not tabs (a tab outside a string, a comment or an annotation is an error, see [A tab character](#a-tab-character)), and indent a continuation line further than the line it continues.

<a id="parse-indentation"></a>

### Incorrect indentation

**Error:** `incorrect indentation (got 5, should be greater than 9)`

The line named is not indented far enough for the place it is in. Two common causes:

**The body of a definition starts left of the definition.**

```l4
GIVEN x IS A NUMBER
      y IS A NUMBER
GIVETH A NUMBER
        result x y MEANS
    x + y
```

Indent the body further than the line that defines the name:

```l4
GIVEN x IS A NUMBER
      y IS A NUMBER
GIVETH A NUMBER
result x y MEANS
    x + y
```

**A chain of `ELSE IF` lined up under the first `IF`.**

```l4
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
      c IS A BOOLEAN
GIVETH A NUMBER
result a b c MEANS
    IF a THEN 1
    ELSE IF b THEN 2
    ELSE IF c THEN 3
    ELSE 4
```

Each `IF` after an `ELSE` starts a new expression that must be indented further than the one before. Use `BRANCH` for a list of conditions instead:

```l4
GIVEN a IS A BOOLEAN
      b IS A BOOLEAN
      c IS A BOOLEAN
GIVETH A NUMBER
result a b c MEANS
    BRANCH
        IF a THEN 1
        IF b THEN 2
        IF c THEN 3
        OTHERWISE 4
```

BRANCH takes the first condition that is TRUE, and OTHERWISE covers the rest. See [BRANCH](../control-flow/BRANCH.md).

---

<a id="parse-tab-character"></a>

### A tab character

**Error:** `A tab character at line 12, column 1.` (several tabs side by side are one error: `3 tab characters at line 12, columns 1 to 3.`)

The error has the code `parse/tab-character`.

L4 does not accept a tab outside a string, a comment or an annotation.
An editor draws a tab as four columns, eight or something else, so two lines can look aligned and not be: a rule indented with tabs can look right on your screen and mean something else to a reader whose editor is set differently.
Spaces are the same everywhere.

Each run of tabs is one error, at the first tab of the run, and every run in the file is listed, so you can see every line to change.
In the example below, the second line has one tab and the third has two side by side, so there are two errors, one on each of those lines.
`<TAB>` stands for the tab character:

```text
DECIDE `is adult` IF
<TAB>p's age >= 18
<TAB><TAB>AND p's age < 150
```

**How to fix it:** replace each tab with spaces.
In the editor, click the lightbulb on the error and choose "Replace the tab with spaces, up to the next multiple of 8 columns": each tab becomes the spaces that reach the next multiple of 8 columns, counting columns from the start of the line (a wide character, such as an East Asian ideograph, or an emoji, is two columns), so the layout is the one a tab had in L4 before it was refused.
The quick fix is not offered on a line where a character above U+FFFF, such as most emoji, comes before the tab, because an editor counts such a character as two units of its own and would put the edit in the wrong place; the error is still reported, and the tab can be replaced by hand.
Most editors can also convert a file's indentation to spaces, and most can show tabs, as an arrow or a dot, so that you can find the ones that are left.
Take care with a tool that replaces every tab in the file, such as `expand`: a tab inside a string is part of the text, and a replacement changes what the string says.

**Where a tab is still allowed.** A tab inside a string literal, a comment (`--`, `//`, `{- -}` and `/* */`) or the text of an annotation is part of that token, and L4 does not refuse it.
Text pasted into a comment from a statute can keep its tabs.
L4 counts such a tab as one column, as it counts a narrow character, and an editor draws it wider.
So code that follows one on the same line can look out of line with the lines above it, though L4 counts the tab as one column.
Keep tabs out of a line that has code after them.
The text of an annotation line is free in the same way, including a line L4 does not understand: an annotation whose name it does not know, or `@lang` followed by a tab, is ignored with a warning, not refused (see [Unknown annotation](#unknown-annotation) and [Malformed annotation](#malformed-annotation)).
The one place a tab after an annotation is refused is after `@nonassertable`, which takes nothing after it.
A tab on a line of its own, or at the end of a line after code, is outside all of these, and is an error.

L4 looks for a tab only once the rest of the file reads as tokens.
If the file also has another character L4 cannot read, such as a curly quote from a word processor, that error is reported first, and the tabs are reported after it is fixed.

---

<a id="parse-second-lest"></a>

<a id="parse-second-hence"></a>

<a id="parse-hence-after-lest"></a>

### A HENCE or LEST for a rule that already has one

**Error:** `This LEST lines up with the clauses of the rule that starts with PARTY at line 12, column 5. That rule already has a LEST, and a rule has one.`

Which rule a `HENCE` or `LEST` belongs to is decided by its column (see [Which rule a HENCE or LEST belongs to](../regulative/consequences.md#which-rule-a-hence-or-lest-belongs-to)).
When that rule already has one, L4 refuses it rather than give it to another rule.
The message names the rule and says why the keyword is that rule's: it lines up with the rule's clauses, it is right of the clauses of the rule that one is nested in, or it is on the rule's first line.

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  deliver
  pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`sale` MEANS
  PARTY Seller
  MUST deliver
  WITHIN 3
  HENCE
    PARTY Buyer
    MUST pay 100
    WITHIN 7
    LEST BREACH BY Buyer
    LEST BREACH BY Seller
```

The second `LEST` lines up with the Buyer's clauses, and the Buyer's rule already has a `LEST`.
The message goes on: `To give it to the rule that one is nested in, write it at column 3, in line with that rule's clauses.`
If it is the Seller's, do that:

```l4
    LEST BREACH BY Buyer
  LEST BREACH BY Seller
```

A second `HENCE` is refused the same way, and so is a `HENCE` written after the rule's `LEST`, with `It comes after that rule's LEST. Write HENCE before LEST.`
When what follows that `HENCE` is not in brackets, the message adds `If what follows HENCE is a rule, or ends with one, put it in brackets, or that rule can take the LEST.`, because a rule written after the `HENCE`, moved before the `LEST` without brackets, can take the `LEST` itself.

---

<a id="parse-hence-or-lest-belongs-to-no-rule"></a>

### A HENCE or LEST that no rule can take

**Error:** `This LEST is at column 1, so it is not part of the rule that starts with PARTY at line 8, column 3: on a later line, a LEST at column 1, where its definition starts (or column 1 inside brackets), or left of both that column and that rule's clauses, ends the rule.`

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF
  deliver
  pay HAS amount IS A NUMBER

GIVETH A DEONTIC Party Action
`sale` MEANS
  PARTY Seller
  MUST deliver
  WITHIN 3
  HENCE
    PARTY Buyer
    MUST pay 100
    WITHIN 7
LEST BREACH BY Seller
```

A `HENCE` or `LEST` on a line of its own at the column where its definition starts, or left of both that column and its rule's clauses, ends the definition, so no rule can take it (see [Which rule a HENCE or LEST belongs to](../regulative/consequences.md#which-rule-a-hence-or-lest-belongs-to)).
The message names the outermost rule above it and says where to write it.
Here it goes on: `To make it that rule's LEST, put what follows its HENCE in brackets, and write the LEST at column 3, in line with that rule's clauses.`

**How to fix it:** write the keyword where the message says, and put what follows the `HENCE` in brackets when the message asks for that too, or the rule written there takes the keyword.
If the keyword's body is on the next line, move the body with it.

---

<a id="parse-ending-misplaced"></a>

### UNTIL or EXPIRES in the wrong place

**Error:** `Only a ban (SHANT or MUST NOT) can have UNTIL as a line of its own. Write the UNTIL as a heading on a line of its own, with the rule under it, further right.`

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF deliver, pay, terminate, `return the deposit`

GIVETH A DEONTIC Party Action
`the sale` MEANS
  PARTY Seller MUST deliver WITHIN 10
  UNTIL PARTY Buyer DOES terminate
```

After a rule it is not clear how much of what stands before it an `UNTIL` ends, so L4 reads it as a heading only.
After a name, brackets or a list of rules the message starts `UNTIL does not go here`, and says the same.

**How to fix it:**

```l4
  UNTIL PARTY Buyer DOES terminate
    PARTY Seller MUST deliver WITHIN 10
```

A ban can have the line because it lasts anyway: `PARTY Tenant SHANT sublet UNTIL PARTY Landlord DOES consent`.
See [UNTIL and EXPIRES](../regulative/UNTIL.md).

---

<a id="parse-ending-hence-unclear"></a>

### A HENCE or a time that could belong to two lines

**Error:** `More than one line ends this part, so it is not clear which of them this HENCE follows.`

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF deliver, pay, terminate, `return the deposit`

GIVETH A DEONTIC Party Action
`the sale` MEANS
  UNTIL PARTY Buyer DOES terminate
  UNTIL PARTY Seller DOES terminate
    PARTY Seller MUST deliver WITHIN 10
  HENCE PARTY Seller MUST `return the deposit` WITHIN 5
```

**How to fix it:** write what follows each ending at the end of its own line, `UNTIL PARTY Buyer DOES terminate HENCE …`, and give it a name if it is long.

The same error comes for a `HENCE` that stands further right than the ending line and further left than the part under it.
In line with the ending line it is what follows the ending; at the start of the part or further right, it belongs to a rule in the part.

The same error is given for a second `HENCE`, where the ending line has one already, and for a `HENCE` or a time after a ban's own `UNTIL`, which could be the ban's or the ending's.
For those, write the `UNTIL` as a heading, with the ban under it.

---

### IF without ELSE

**Error:** `unexpected ...` followed by `expecting %, ELSE, or space token` (at the end of a file, `unexpected end of input`)

```l4
GIVEN condition IS A BOOLEAN
GIVETH A NUMBER
result condition MEANS IF condition THEN 1
```

IF is an expression: it has to give a value whether the condition is TRUE or FALSE, so the ELSE is required.

**How to fix it:** Add the ELSE:

```l4
GIVEN condition IS A BOOLEAN
GIVETH A NUMBER
result condition MEANS IF condition THEN 1 ELSE 0
```

---

### Arguments on the lines below a function

**Error:** `unexpected 100` (the first argument), followed by a list of what was expected

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
      c IS A NUMBER
GIVETH A NUMBER
triple a b c MEANS a + b + c

r MEANS triple
    100
    200
    300
```

Arguments written on their own lines below a function name are not read as its arguments.

**How to fix it:** Write the arguments on the same line, or use `OF` with commas:

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
      c IS A NUMBER
GIVETH A NUMBER
triple a b c MEANS a + b + c

r MEANS triple OF 100, 200, 300
s MEANS triple 100 200 300
```

---

<a id="check-ambiguous-phrase"></a>

### Calls in a row that read two ways

**Error:** `This can be read in more than one way, such as`, followed by two readings

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
GIVETH A NUMBER
a `plus` b MEANS a + b

#EVAL 1 `plus` 2 `plus` 3
```

Two infix calls in a row can mean ``(1 `plus` 2) `plus` 3`` or ``1 `plus` (2 `plus` 3)``.

**How to fix it:** Add brackets around the call that comes first: ``#EVAL (1 `plus` 2) `plus` 3``.

---

<a id="check-unreadable-phrase"></a>

### A call L4 cannot read

**Error:** `I cannot read this as a call of`, followed by the function, with `_` for each input

```l4
GIVEN cond IS A BOOLEAN
      x IS A NUMBER
      y IS A NUMBER
GIVETH A NUMBER
`choose` cond `then` x `else` y MEANS IF cond THEN x ELSE y

#EVAL `choose` TRUE `else` 1 `then` 2
```

The words are in the wrong order, or an input is missing.

**How to fix it:** Write the words in the order of the definition, with every input: ``#EVAL `choose` TRUE `then` 2 `else` 1``.

- If the message adds that a name **hides** the function, a `GIVEN`, `LET` or `WHERE` nearby defines a name spelled like the function's first word. Rename that name.
- `Items written in a row are read as a call, but neither of the first two items here is a function` means two values stand side by side, such as `1 2`. Put an operator between them.

---

<a id="parse-unexpected-double-equals"></a>

### Double equals sign

**Error:** `unexpected ==`

```l4
GIVEN x IS A NUMBER
GIVETH A BOOLEAN
result x MEANS x == 5
```

L4 writes equality with a single `=`, or `EQUALS`. There is no assignment in L4, so `=` is never ambiguous.

**How to fix it:**

```l4
GIVEN x IS A NUMBER
GIVETH A BOOLEAN
result x MEANS x = 5
```

---

### Curly quotes and dashes from a word processor

**Error:** ``This is ’ (Right Single Quotation Mark, U+2019). It looks like `'`, but L4 only understands the plain one.`` (or the same for another curly quote, dash or ellipsis)

**What you wrote:**

If you drafted your contract in Microsoft Word, Pages or Google Docs and pasted the text into L4, the word processor has quietly swapped some of your punctuation for fancier-looking lookalikes as you typed. A straight apostrophe (`'`) becomes a curly one (`‘` or `’`). A straight quotation mark (`"`) becomes a curly pair (`“` and `”`). Two hyphens (`--`) become a long dash (`—` or `–`). Three dots (`...`) become a single ellipsis character (`…`). None of these look wrong to a human reader — that is the whole point of AutoFormat — but L4 does not recognize them:

```l4
GIVEN p IS A Person
DECIDE `is adult` IF p’s age >= 18
```

That apostrophe looks ordinary, but it is a Right Single Quotation Mark (`’`), not the plain one L4's `'s` (the "read a field off something" operator) expects.

**What went wrong:** L4 tells you exactly which character is the problem, rather than the generic "unexpected token" you would otherwise get:

```
This is ’ (Right Single Quotation Mark, U+2019). It looks like `'`, but L4
only understands the plain one.

Word processors such as Word, Pages and Google Docs swap plain punctuation
for curly lookalikes as you type, so this usually means the text was pasted
in from one.

Replace it with `'`.
```

The message shows you the actual character on your screen, not just its name — so if your editor's font makes it hard to tell `'` and `’` apart, the message itself doesn't ask you to. It also names the Unicode code point and the plain character the glyph is standing in for. It never shows you the usual "expecting one of: ..." list, because that list is for someone who already knows the grammar — here the fix is simpler than that.

**How to fix it:** In the editor, click the lightbulb (or run the "Quick Fix" command) on the flagged character and choose the suggested replacement. For a whole file pasted in from a word processor, use "Straighten all smart punctuation in this file" instead — it walks the document fixing every occurrence in one go and tells you how many it changed. (If straightening would still leave the file with an error — most often an opening curly quote whose closer is on a different line than L4 looked for it — this whole-file action does not offer itself at all, so it never reports a count that implies a finished repair it did not make; fix the flagged character it does show you and try again.)

**The dash is genuinely ambiguous, and you may need to pick.** The message itself says which spelling it thinks you meant. Word turns both a minus sign surrounded by spaces and a double-hyphen comment marker into the same long dash, so L4 cannot always tell which one you meant. The quick fix on a single dash offers two choices — "Replace with `-`" (arithmetic) and "Replace with `--`" (start a comment) — and **the one that matches this dash's own position in the file is listed first and is the one your editor's default Quick Fix applies.** That is the same position rule the whole-file straighten uses: a dash that starts its line, or that has two or more spaces before it, is treated as the start of a comment and offered `--` first; anywhere else `-` is offered first. The other spelling is always there as the second choice, for the cases the heuristic cannot see (for instance a subtraction that happens to start a continuation line).

**What is deliberately left alone:** curly quotes that already sit inside a string literal (quoting a clause of a statute, say) or inside a backtick-quoted name are not flagged at all, and the whole-file straighten does not touch them either. Those are legitimate typographical quotation marks in the middle of quoted prose — L4's own example library uses them that way on over 350 lines — and L4 already lexes them without complaint. The diagnostic above fires only where the curly character is doing a job in the code itself: opening a string, standing in for `'s`, or replacing `...`. The one further exception is a name that fails to resolve — if straightening the curly characters out of it would make it match something already in scope, L4 offers that as a suggested fix too.

**A related, gentler warning: an invisible non-breaking space.** A word processor (or a browser you copied text from) sometimes inserts a _non-breaking space_ — U+00A0 — instead of an ordinary one, most often around a number or a unit, so a line does not wrap in the wrong place. It looks completely ordinary and L4 does not refuse it: L4 treats it as whitespace, your code keeps parsing, and indentation-sensitive layout still works. That is exactly why it is worth a warning rather than nothing at all — an invisible character that happens to work today is still a trap for a future search-and-replace or diff. You will see it as a yellow squiggle, not a red one:

```
non-breaking space (U+00A0) used where a normal space was expected — this
usually comes from pasted text; replace it with an ordinary space.
```

**How to fix it:** click the lightbulb on the flagged space and choose "Replace with an ordinary space" — or run "Straighten all smart punctuation in this file", which replaces every non-breaking space in the document as well as any curly quotes, dashes and ellipses it finds.

---

### GIVEN at column 1 meant for the section

**Error:**

```
This GIVEN starts at column 1, so it is the signature of the declaration
below it -- and that declaration never uses

  `the rate`

If `the rate` was meant as an input for the whole of

  § S

indent the GIVEN so that it starts past the § of the heading:

  § <heading>
      GIVEN `the rate` IS A <type>
```

It arrives alongside a pair of "The names in a type signature must match those in the definition" errors, which have the same cause.

**What you wrote:**

```l4
§ S

GIVEN `the rate` IS A NUMBER
DECLARE Applicant
    HAS name IS A STRING
```

**What went wrong:** A `GIVEN` belongs to the section only when it starts at a column past the heading's `§`. At column 1 it lists the facts the declaration immediately below it is told about the case (its **"inputs"**) — so L4 tried to give `Applicant` an input called `the rate`, which `Applicant` never mentions. A paste, or a re-indent that straightened the file's left margin, is the usual way to arrive here.

**How to fix it:** Indent the `GIVEN` past the `§`, on the line after the heading:

```l4
§ S
    GIVEN `the rate` IS A NUMBER

DECLARE Applicant
    HAS name IS A STRING
```

**Note:** the check fires for a `DECLARE` or an `ASSUME` below the `GIVEN`, not for a `DECIDE`. A decision that ignores one of its own inputs is an ordinary thing to write, and is indistinguishable from a section `GIVEN` that has been pushed back to column 1. So if a rule that should read a section-wide name is asking whoever calls it for an input instead, check the column of its `GIVEN` yourself. See [The section `GIVEN`](../syntax/section-given.md).

---

### A NOT with a connective on a deeper line

**Warning:**

```
NOT binds tighter than AND, OR, IMPLIES, UNLESS, RAND and ROR, so the AND on line 5 is no longer part of what this NOT negates.
Value may change: what moves out of the NOT is more than quoted text under one AND or one OR.
This NOT now negates only

  `has a permit`

and the whole reads as

  (NOT `has a permit`) AND …

Until this release, a connective indented further right than its NOT was inside it, and this read as

  NOT (`has a permit` AND …)

If that was the meaning, write those brackets in. If the new reading is the meaning, put brackets around the NOT and that alone, as above, and this warning goes.
This warning is a one-release transition aid (SET-OPERATORS-SPEC §18.4, R-NOT-2, Q3).
```

**What you wrote:**

```l4
GIVEN `has a permit` IS A BOOLEAN
      `paid the fee` IS A BOOLEAN
DECIDE `must apply` IF
    NOT `has a permit`
        AND `paid the fee`
```

**What went wrong:** nothing went wrong in the file, which is still checked and run. What changed is the meaning of the `NOT`. `NOT` binds tighter than `AND`, `OR`, `IMPLIES`, `UNLESS`, `RAND` and `ROR` now ([How far does NOT reach?](../operators/logical.md#how-far-does-not-reach)), so the rule above means "they have no permit, and they paid the fee". Until that change the `AND` on the next line, because it started further right than the `NOT`, was inside it, and the same lines meant "it is not the case that (they have a permit and paid the fee)". The two disagree whenever the person has no permit, and no error told you, so L4 says so here, once for each `NOT` it changed.

The second line of the message says which of two kinds the change is. "Value may change" means that something other than a run of quoted strings moved out of the `NOT`, as above. "Rendering only" means that only quoted strings, such as a label written `... "of the purchaser"`, moved out, joined by one kind of connective, all `AND`-like or all `OR`-like: an inert string is true under an `AND` and false under an `OR`, so the rule's value cannot change, but the tree does, and a trace, a ladder diagram and `l4 render` show the `NOT` over less. A string after `UNLESS`, `IMPLIES`, `RAND` or `ROR`, or a run that mixes `AND` and `OR`, is not that, and is "Value may change". A connective written as a ditto (`^`) is named as the connective it copies.

**How to fix it:** say which reading you meant.

```l4
-- the whole of "has a permit and paid the fee" is negated: what the lines used to mean
DECIDE `must apply` IF NOT (`has a permit` AND `paid the fee`)

-- only "has a permit" is negated: what they mean now, with the warning gone
DECIDE `must apply` IF (NOT `has a permit`) AND `paid the fee`
```

A connective in the `NOT`'s own column, or further left, never was inside it, so it draws no warning. Nor does one on the `NOT`'s own line, which was an error until this change, or a comparison, which a `NOT` takes as before. Code that reads the same under both rules, with the brackets written, keeps doing so.

### A percent sign after the last input of a call

**Warning:**

```
A % divides only what is written just before it, so this % divides the last input of the call, not what the call gives.
Value may change, unless what the call gives is a fixed multiple of that input.
This now reads as

  `interest on` 100 (5%)

Until this release, a % after the last input of a call divided what the call gives, and this read as

  (`interest on` 100 5)%

If that was the meaning, write those brackets in. If the new reading is the meaning, put brackets around the input and its %, as above, and this warning goes.
This warning is a one-release transition aid.
```

**What you wrote:**

```l4
GIVEN amount IS A NUMBER
      rate   IS A NUMBER
GIVETH A NUMBER
`interest on` amount rate MEANS amount * rate + 1

#EVAL `interest on` 100 5%
```

**What went wrong:** nothing went wrong in the file, which is still checked and run.
What changed is what the `%` divides.
A `%` divides only what is written just before it ([Other operators](../operators/README.md#other-operators)), so the line above is `` `interest on` 100 (5%) ``, which is 6.
Until this change a `%` after the last input of a call divided what the call gives, so the same line was ``(`interest on` 100 5)%``, which is 5.01.
No error told you, so L4 says so here, once for each `%` that this changed.

It warns where a `%` follows the last input of a function applied to the items after it (`inc 50%`), or of a rule that starts with a word and ends with an input (`` `the larger of` 50 `and` 1% ``).
It warns at the top of a line, and inside an input of an infix call such as ``50 `plus` inc 10%``.
The two readings agree when what the call gives is a fixed multiple of that input, as for `` `halve` 50% `` with `` `halve` n MEANS n / 2 ``, so a line can draw the warning and keep its value.

**How to fix it:** say which reading you meant.

```l4
-- a hundredth of what the call gives: what the line used to mean
#EVAL (`interest on` 100 5)%

-- the call applied to 5%: what it means now, with the warning gone
#EVAL `interest on` 100 (5%)
```

Nothing that read the same before draws the warning: a `%` on a lone number (`50%`), on an input after `OF` (`inc OF 50%`), inside the call's own brackets (`inc (50%)`), after the call's brackets (`(inc 50)%`), or after an input of an infix call (``50 `plus` 10%``).
Nor does a `%` after an input that is not the last, which was an error until this change.

### Arithmetic over several lines that the layout groups otherwise

**Warning:**

```
This arithmetic runs over more than one line, and L4 groups it by the columns of its operators and not by the usual precedence, so its value may not be what the same operators give on one line.
Grouped by precedence, they read

  (200 TIMES 1) PLUS 7

and the layout groups them as

  200 TIMES (1 PLUS 7)

If the layout's grouping is meant, put its brackets in. If the grouping by precedence is meant, put its brackets in, or write each operator at the start of its line, all in one column. Either way this warning goes.
```

**What you wrote:**

```l4
`amount` MEANS
    200 TIMES 1 PLUS
    7

#EVAL `amount`
```

**What went wrong:** nothing went wrong in the file, which is still checked and run, and the exit status does not change.
An expression over several lines is grouped by the columns of its operators ([Several lines](../operators/logical.md#several-lines)): an operator at the end of a line, or on a line indented further right than the one above, takes its neighbours first.
For `AND` and `OR` that is on purpose.
For arithmetic it changes the amount: the lines above are `200 TIMES (1 PLUS 7)`, which is 1600, and the same operators on one line are `(200 TIMES 1) PLUS 7`, which is 207.
No error told you, so L4 says so here, once for each run of arithmetic whose grouping the layout changed, with the span from its first operand to its last.

It compares the grouping the layout gave with the grouping that precedence gives the same operands and operators, as on one line, for each run of `PLUS`, `MINUS`, `TIMES`, `DIVIDED BY` and `MODULO`.
It warns where the value can differ.
A long run is shown with each operand cut to 24 characters, and each grouping is cut at 400 characters, so that the part where the two differ can lie past the cut.
A regrouping that gives the same value draws none: `100 PLUS 10 MINUS` with `5` on the next line is `105` either way, and so is a product of three numbers.
A run with a `MODULO` that is grouped otherwise always draws it.
A bracketed group is one operand, and the arithmetic inside it is checked by itself.
`AND`, `OR`, the comparisons and `FOLLOWED BY` grouped by their columns draw none, unless the grouping changes a run of arithmetic.
A function declared with `@infixl`, `@infixr` or `@infix` is not an operator here, and its layout is not checked.
An operand is one unit: the last input of a call written with `OF`, the `ELSE` branch of an `IF` and the last arm of a `BRANCH` take what follows them on one line, and the check does not say so.
Where `PLUS` and `MINUS` are overloaded (the union and difference of sets, a date with a fraction of a day), a regrouping that is the same number is taken to be the same value.

**How to fix it:** say which grouping you meant.

```l4
-- what the lines mean now, with the warning gone
`amount` MEANS 200 TIMES (1 PLUS 7)

-- what the same words mean on one line, with the warning gone
`amount` MEANS
    (200 TIMES 1) PLUS
    7

-- or each operator at the start of its line, all in one column: the usual precedence
`amount` MEANS
    200
    TIMES 1
    PLUS 7
```

See [A sum over several lines](../operators/arithmetic/README.md#a-sum-over-several-lines).

---

<a id="lint-list-of-bullets"></a>

### LIST above bullets

**Warning:**

```
LIST is followed here by bullets, and bullets are a list already, so this is a list that holds one list: the list of the bullets.
A rule that counts the members of it, or asks something of each of them, sees one member.

If the list of the bullets is what you meant, write ( in place of LIST, and ) after the last bullet:

  (
    • 1
    • 2)

Where the bullets are the whole of a definition, they need no brackets: take out the word LIST.

If you do mean a list that holds one list, write the inner list on one line, in brackets, with its own LIST: LIST (LIST 1, 2).
```

**What you wrote:**

```l4
IMPORT prelude

numbers MEANS LIST
  • 1
  • 2

#EVAL count numbers
```

**What went wrong:** The bullets are a list already, so `LIST` above them makes a list of one list, and `count numbers` is 1, not 2.
The warning is for `LIST` with nothing after it but a block of bullets.
`LIST` with its items on the same line, `LIST 1, 2`, and a list that holds such a list, `LIST (LIST 1, 2)`, are not warned about.

**How to fix it:** Here the bullets are the whole of the definition of `numbers`, so take out the word `LIST` and leave the bullets as they are.
Where the list is an input of a call, as in `count LIST` above bullets, put the bullets in brackets: write `(` in place of `LIST`, and `)` after the last bullet.
If a list that holds one list is what you want, write `LIST (LIST 1, 2)`.

---

## Types

### Pipes in sum types

**Error:** `expecting operator char`, pointing at the first `|`

```l4
DECLARE Colour IS ONE OF
    Red | Green | Blue
```

L4 does not separate the alternatives of a type with `|`.

**How to fix it:** Use commas, or one alternative per line:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

DECLARE Shape IS ONE OF
    Circle HAS radius IS A NUMBER
    Square HAS side IS A NUMBER
```

See [DECLARE](../types/DECLARE.md).

---

### Bare positional payload in sum types

**Error:** `unexpected NUMBER` followed by `expecting ,, ;, HAS, end of input, or space token`

```l4
DECLARE Shape IS ONE OF
    Circle NUMBER
```

An alternative that carries data names each field with `HAS`. L4 has no unnamed fields.

**How to fix it:** Name the field:

```l4
DECLARE Shape IS ONE OF
    Circle HAS radius IS A NUMBER
```

You also see this message when a later field on the same line is missing its `IS`, as in `Rectangle HAS width IS A NUMBER, height NUMBER`.
L4 has read `height` as a new alternative, not as a second field.
Write `height IS A NUMBER`.
A later field on its own line, directly under a first field that starts to the right of the value's name, gets the message `expecting IS or space token` instead, because L4 reads a name there as a field.
A later field on a line that is not directly under the first field, or under a first field in the value's own column or to the left of it, gets the message above.
See [DECLARE](../types/DECLARE.md).

---

### Branch type mismatch

**Error:** `All branches of an IF-THEN-ELSE or a BRANCH must have the same type.`, followed by the type expected and the type found

```l4
GIVEN x IS A NUMBER
GIVETH A STRING
result x MEANS
    BRANCH
        IF x < 0 THEN "negative"
        IF x = 0 THEN 0
        OTHERWISE "positive"
```

Every branch of an IF, a BRANCH or a CONSIDER must give a value of the same type. Here two give a STRING and one a NUMBER.

**How to fix it:**

```l4
GIVEN x IS A NUMBER
GIVETH A STRING
result x MEANS
    BRANCH
        IF x < 0 THEN "negative"
        IF x = 0 THEN "zero"
        OTHERWISE "positive"
```

---

<a id="check-wrong-argument-count"></a>

### Wrong number of inputs

**Error:** `The function add (defined at ...) expects 2 inputs, but here it is given 3 inputs.`

A call gives a function more or fewer inputs than its `GIVEN` names.

**How to fix it:** Check the function's `GIVEN` and give one input for each name, in the same order. If you meant to give fewer (partial application), make sure the context supports it:

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
GIVETH A NUMBER
add a b MEANS a + b

#EVAL add 1 2
```

---

<a id="check-type-mismatch"></a>

### Input of the wrong type

**Error:** `The first input of function append (defined at ...) is expected to be of type LIST OF a but is here of type STRING`

A function was given a value of a type it does not take. A common case is mixing up two prelude functions with similar names:

| Function | Written            | Works on | Example                          |
| -------- | ------------------ | -------- | -------------------------------- |
| `APPEND` | between its inputs | STRING   | `"hello" APPEND " world"`        |
| `append` | before its inputs  | LIST     | `append (LIST 1, 2) (LIST 3, 4)` |

**How to fix it:** Use the function for the type you have. `CONCAT` also joins strings, and needs no import:

```l4
IMPORT prelude

DECIDE greeting IS "hello" APPEND " world"
DECIDE numbers IS append (LIST 1, 2) (LIST 3, 4)
DECIDE `the same greeting` IS CONCAT "hello", " world"
```

---

<a id="check-rule-types-left-out"></a>

### A rule that works for any type leaves a type out

**Error:** ``The rule `same` (line 4) works for any type, because its GIVEN says IS A TYPE, and a rule that works for any type must write all its types.`` followed by what is missing, `the type of its result` or `the type of the input ...`

```l4
GIVEN a IS A TYPE
      x IS AN a
      y IS AN a
same x y MEANS x EQUALS y
```

A rule with a type parameter (`GIVEN a IS A TYPE`) is called at a different type each time.
L4 checks each call against the types the rule writes, so the rule must write them all: its `GIVETH`, and the type of each input.
This rule has no `GIVETH`.

**How to fix it:** Write the missing type.

```l4
GIVEN a IS A TYPE
      x IS AN a
      y IS AN a
GIVETH A BOOLEAN
same x y MEANS x EQUALS y
```

A rule with no type parameter may still leave its types out, and L4 infers them: see [Type parameters and inference](../types/README.md#type-parameters-and-inference).

**If the rule it names is the prelude's `pairToDict`**, your library is older than your `l4`: the prelude that comes with this `l4` writes that rule's `GIVETH`, and an older one does not.
Every file that imports the prelude then also reports that the imported module has errors.
Unset `JL4_LIBRARY_PATH`, so that `l4` uses the prelude built into it, or update the library to match your `l4`.

---

<a id="check-untyped-rule-bound-to-type-variable"></a>

### A rule with no types written, used inside one that works for any type

**Error:** ``A rule that leaves some of its types out was used, directly or through another rule, inside a rule that works for any type. That fixed its type to `a`, a type that exists only inside that rule``, followed by the rule that left its types out and where it is defined

```l4
helper x MEANS x

GIVEN a IS A TYPE
      x IS AN a
GIVETH AN a
`pass it on` x MEANS helper x

#EVAL helper 3
```

`helper` writes no types, so L4 infers them from where it is used.
Its only use so far is inside `pass it on`, where its input and its result are of type `a`.
That `a` belongs to `pass it on` alone, so `helper 3`, anywhere else, cannot be checked.
The rule may be in another file: the message then gives that file and line.

**How to fix it:** Give the rule the message names a type parameter of its own, and write all its types.

```l4
GIVEN a IS A TYPE
      x IS AN a
GIVETH AN a
helper x MEANS x
```

The whole example, which checks and runs, is [untyped-rule-own-type-parameter.l4](untyped-rule-own-type-parameter.l4).
A fixed type such as `GIVEN x IS A NUMBER` does not mend it: `pass it on` passes `helper` a value of its type `a`, and no fixed type fits that call, so the check then stops at the call with a type mismatch.

If `helper` is meant for one type only, the call inside `pass it on` is the mistake: write `pass it on` without it, or give `pass it on` that type in place of its type parameter.

---

### A name in an action that does not fit its slot

**Error:**

```text
In this action, `standard deposit` names something already in scope, so it
refers to that thing rather than introducing a new name. Read that way it
does not fit the slot it is in, which is expected to be of type

  NUMBER

but is here of type

  STRING

There are two ways to fix this, and which one is right depends on what
you meant. If you meant the thing `standard deposit` names, then this action's
type is wrong here. If you meant a name that stands for anything, give
it a spelling nothing else is using.
```

**What you wrote**, in a file called `mismatch.l4`:

```l4
DECLARE Firm IS ONE OF Acme
DECLARE Act IS ONE OF `pay deposit` HAS amount IS A NUMBER

`standard deposit` MEANS "five hundred"

GIVETH A DEONTIC Firm Act
`lease` MEANS
  PARTY Acme
  MUST `pay deposit` `standard deposit`
  WITHIN 10
```

**What went wrong:** The error is `check/type-mismatch`, the code of [Input of the wrong type](#input-of-the-wrong-type), in the form it takes in an action.
A name written as an input of an action refers to what it names when it names something in scope, so its type has to fit the slot it fills.
Here the name is a `STRING` and the slot holds a `NUMBER`.
The note that the name refers to something stands beside this error, [A name in an action refers to something in scope](#a-name-in-an-action-refers-to-something-in-scope), since the name has been resolved.
A name that names nothing is a placeholder that matches anything, and draws neither.

**How to fix it:** The message gives the two ways.
If the thing the name names was meant, correct the type of the field in the action, or the value the name stands for.
If a name that matches any amount was meant, give it a name that nothing else in scope uses.

**In an action type with a parameter.** Where the rule's `GIVETH` names the action type with its parameters settled, as in `GIVETH A DEONTIC Actor (Act OF NUMBER, Actor)`, a name whose value fits its field but not what the `GIVETH` says is reported at the argument, as above: `MUST hand price seller`, with `price MEANS "five"`, gets this message at `price`.
Where the `GIVETH` names a type that holds a function, or a type variable of the rule, it is reported on the whole definition instead: with a type variable `t` of the rule in `GIVETH A DEONTIC Actor (Act OF t, Actor)`, "The type of this definition must match its type signature ... namely `DEONTIC OF Actor, (Act OF t, Actor)` but is here of type `DEONTIC OF Actor, (Act OF STRING, Actor)`".

**Two parts of one rule that do not fit.** In an `RAND` or an `ROR`, and in a `BRANCH`, an operand or a branch that does not fit the type the rule's `GIVETH` names is reported where it is, so two that do not fit are two errors, one for each: `(PARTY 5 MUST give 1 WITHIN 10) RAND (PARTY 6 MUST give 2 WITHIN 10)` and `BRANCH IF urgent THEN 5 OTHERWISE 6`, with `GIVETH A DEONTIC Actor PAct`.
For an operand of `RAND` or `ROR` the message says which operator it is of, as in "The first input of RAND is expected to be of type", and for a `BRANCH` it begins "All branches of an IF-THEN-ELSE or a BRANCH must have the same type".
The same two operands inside `LIST (…)`, whose elements are not checked against the type, are one error, on the whole definition.

---

### Two types with the same name

**Error:** a type mismatch whose two types are spelled the same, each followed by where it was declared, such as `Verdict (Verdict defined at verdicts.l4:1:9-16)` against `Verdict (Verdict defined at verdicts.l4:3:9-16)`

```l4
DECLARE Verdict IS ONE OF yes, no

DECLARE Verdict IS ONE OF maybe, perhaps

GIVEN x IS A BOOLEAN
`pick` MEANS IF x THEN yes ELSE maybe
```

The file declares two different types called `Verdict`, and `yes` belongs to the first and `maybe` to the second.
So the two branches of the `IF` have different types, though both are called `Verdict`.
When the two types of a mismatch are spelled the same, L4 adds where each was declared, so that you can tell them apart.
The numbers after the file name are the line, then the columns.

Writing the name of such a type, in a `GIVETH` for example, gives a different message: [several definitions with the same name](#several-definitions-with-the-same-name), because L4 cannot tell which of the two you mean.

**How to fix it:** Declare each name once.
Rename one of the two types, or delete the `DECLARE` that repeats the other.

---

<a id="check-ambiguous-identifier"></a>

<a id="check-ambiguous-type"></a>

### Several definitions with the same name

**Error:** `There are multiple definitions for the identifier Date and I do not have sufficient information to make a choice between them.`, followed by the candidates and their types

Some names have several definitions told apart by their types, such as `Date` and `Time` in the date and time libraries. When L4 cannot tell from the context which one is meant, it asks. This often happens when such a call is followed by a word written between two inputs, as in ``Date 10 1 2024 `is before` Date 11 1 2024``.

**How to fix it:** Put each call in parentheses, or say the expected type with `GIVETH`:

```l4
IMPORT daydate

#EVAL (Date 10 1 2024) `is before` (Date 11 1 2024)
```

A type you declare yourself is ambiguous in the same way when it has the same name and the same number of parameters as a built-in type.
`DECLARE EVENT party action HAS ...` clashes with the built-in `EVENT`, and `DECLARE MAYBE a HAS ...` with the built-in `MAYBE`.
L4 then reports this error at each place that names the type, with your type and the built-in one as the two options, and nothing else about the use.
Give your type another name.
A type called `EVENT` with no parameters is not affected, because the built-in `EVENT` takes two.

---

## Names and imports

<a id="check-unknown-identifier"></a>

### I could not find a definition for the identifier

**Error:** `I could not find a definition for the identifier`, then the name, then `which I have inferred to be of type:` and the type L4 expected it to have

L4 met a name that nothing in scope defines. The usual causes:

- **A library is not imported.** `map`, `filter`, `all`, `any`, `sum`, `fromMaybe` and `APPEND` come from the prelude, which is never loaded automatically. Add `IMPORT prelude`. The same goes for `Date` (`IMPORT daydate`) and the other [standard libraries](../libraries/README.md).
- **A typo or a different spelling**, in a function name or a field name: `person's fullname` where the record declares `full name`. The type L4 shows helps: for a field it is `FUNCTION FROM Person TO ...`.
- **The wrong case.** Keywords and built-in values are upper case: `TRUE` and `FALSE`, not `True` or `true`; `NOTHING`, `JUST`, `LEFT`, `RIGHT`.
- **An `IMPORT` below a section heading.** `IMPORT` lines count only before the first `§`; one placed after it is not read, so the names it should bring in are not defined. L4 reports the `IMPORT` itself as an error, [An IMPORT below a § heading](#import-under-heading). Move it to the top of the file.
- **A name defined somewhere it cannot be seen.** A name defined in the `WHERE` or `LET` of one definition exists only inside that definition.
- **A name that an action binds, read where the act was not done by one party.** `PARTY P SHANT pay amount WITHIN 5 HENCE (PARTY Q MUST pay (amount PLUS 1))` reads `amount` in a `HENCE` that runs when nobody paid, and the `HENCE` of a group's `ONCE ALL HAVE` runs once for all of its members, each of which bound its own. L4 says so: `The name amount has no value here`, then where the action binds it and why this `HENCE` has no value for it. Where the name is written in an action there, it is a new name and matches any value; see [Action patterns](../regulative/consequences.md#action-patterns-reference-or-wildcard).
- **The act of a duty under a heading that is misspelled or incomplete**, as in ``MUST `Salle`.ship`` where the section is called `Sale`. Where the act is written without inputs, L4 says so: `I could not find an act or a value called`, then the name. Write every heading above the definition, from the outermost: `` `The contract`.`Sale`.ship ``.
- **A type that was never declared**, such as `Money` in `GIVEN amount IS A Money`. L4 reports the type at every place it is written, each at its own position, and nothing else about it: a `Money` as the type of two `GIVEN` inputs and of the `GIVETH` is three errors, and the rule that uses a `Money` is not also reported as having the wrong type.

**How to fix it:** Correct the spelling, or add the `IMPORT`:

```l4
IMPORT prelude

DECIDE total IS sum (LIST 1, 2, 3)
DECIDE `is ready` IS TRUE
```

---

<a id="check-duplicate-named-input"></a>

### An input given twice in one WITH

**Error:**

```
The input `rate` is given twice in this WITH.
Remove one of them: an input can be given one value in a call, and L4 cannot tell which of the two you meant.
```

For a record that is built, the message says "The field" in place of "The input".

A call with `WITH` gives the same name two values.
This holds for an input of the rule, for an input of the section the rule is in, and for a field of a record or of an alternative that carries fields.
L4 cannot tell which of the two values you meant, so it does not run the call.
The error points at the second writing, and at each one after it.

**What you wrote:**

```l4
§ `Rates`
    GIVEN rate IS A NUMBER

GIVETH A NUMBER
`the fee` MEANS 100 TIMES rate

#EVAL `the fee` WITH rate IS 1, rate IS 2
```

**How to fix it:** Delete the writing you did not mean.
To work out the same rule at two values, write two calls.

A field given twice in a `BUT WITH` has its own message: `check/duplicate-update-field`, "The field ... is given twice in this BUT WITH".

---

<a id="check-let-over-section-input"></a>

### A LET over an input of a section

**Error:**

```
This LET gives `rate` a value of its own, but `rate` is also an input of a section of this file.
```

A `LET` that gives a name which a section of the file has as an input (a `GIVEN` below the section's heading) does not change what the rules called from here read.
This holds in every section of the file, because a rule can read the inputs of them all.
They read the section's input, so the rule would use two different values of `rate` side by side: the `LET`'s own in its body, and the one supplied to the section in everything it calls.
A `LET` that gives a name which the rule already uses for something of its own, such as an input, a `WHERE` name or an outer `LET`, is refused in some places and accepted in others, so give it a name of its own there too.
A `LET` over a name that the file defines is refused too, with [its own message](#a-let-over-a-definition-of-the-file); one over a name from a file that this one imports is not.

**What you wrote:**

```l4
§ `Rates`
    GIVEN rate IS A NUMBER

GIVETH A NUMBER
`the fee` MEANS 100 TIMES rate

GIVETH A NUMBER
`the late fee` MEANS
  LET rate MEANS 2
  IN  `the fee` PLUS rate
```

**How to fix it:** To work out a rule that is called here with another value, write it with `WITH` at the call: `` `the fee` WITH rate IS 2 ``.
If the rule that is called has inputs of its own, give them by name in the same `WITH`: `` `the fee` WITH days IS 5, rate IS 2 ``.
Or give the `LET` a name that is not an input of a section.

---

<a id="check-let-over-file-definition"></a>

### A LET over a definition of the file

**Error:**

```
This LET gives `the rate` a value of its own, but `the rate` is also a rule or an ASSUME that this file defines.
```

A `LET` that gives a name which the file defines does not change what the rules called from here read.
They read the file's definition, so the rule would use two different values of `the rate` side by side: the `LET`'s own in its body, and the file's in everything it calls.
The definition is a rule (`DECIDE` or `MEANS`) or an `ASSUME`, in any section of the file.
Four kinds of name are not refused: a name from a file that this one imports (a `LET` over `sum`), a constructor of a `DECLARE`, a field of a `DECLARE`, and a word of a mixfix rule that no whole rule has as its name.
A `LET` named like a field is common, and it hides nothing that a rule called from its body reads.

**What you wrote:**

```l4
GIVETH A NUMBER
`the rate` MEANS 100

GIVETH A NUMBER
`the late fee` MEANS
  LET `the rate` MEANS 2
  IN  `the rate` PLUS 1
```

**How to fix it:** Give the `LET` a name that the file does not define.

If you meant the rules that are called here to use the other value, make the name an input: `WITH` can give another value to an input, but not to a definition.
Delete the definition, and write a `GIVEN` for the name directly below a `§` heading, indented.
Then give its value at each call, and in every other question that reads it, because the file no longer defines one:

```l4
§ `Fees`
    GIVEN `the rate` IS A NUMBER

GIVETH A NUMBER
`the fee` MEANS 3 TIMES `the rate`

GIVETH A NUMBER
`the late fee` MEANS `the fee` WITH `the rate` IS 2
```

---

<a id="check-outside-meaning-not-taken"></a>

### An input or a local name keeps a name that means something else too

**Note** (severity Information), beside one or more errors:

```text
`notice` here is an input for which no type is written.
So L4 did not look for another meaning of it outside this rule. There is:

  the constructor `notice` of `Reason` (defined at reasons.l4:2:5-11)

If you mean that one, give the input another name.
Or, if the input is not a function, write its type:

  GIVEN notice IS A ...
```

**What you wrote:**

```l4
DECLARE Reason IS ONE OF
    notice HAS days IS A NUMBER
    other

GIVEN notice
GIVETH A Reason
`why` notice MEANS IF notice THEN notice 3 ELSE other
```

**What it means:** A name that is one of the rule's inputs means that input.
There is one exception: where the name is followed by inputs of its own, as in `notice 3`, and the input's type is written and is not a function, L4 looks for something else of that name outside the rule, such as a constructor.
An input with no type might be a function, so it keeps the name, and the file is then often refused.
The errors do not say why, and some point at another line.
The note says it at the name, and lists the meanings outside the rule.
The same goes for a name that is defined with `WHERE` or `LET`, or that a pattern gives.
The note is given only when the file has an error.

**How to fix it:** Give the input, or the name inside the rule, another name.
Or, if it is not a function, write its type: `IS A NUMBER` after an input, or `GIVETH A NUMBER` above a `WHERE` definition.
No type can be written on a `LET` name or a name from a pattern, so give those another name.
If two of the meanings outside the rule fit, L4 then asks which one you mean ([`check/ambiguous-identifier`](#check-ambiguous-identifier)).
If you did mean the input or the name inside the rule, ignore the note; the fault is in one of the errors.

---

<a id="import-module-not-found"></a>

### Module not found

**Error:** `I could not find a module with this name: helpers`, then `Nothing it defines is in scope here; names you expected from it are reported as undefined.`, then `I have tried the following locations:` and the places that were tried, once each, in the order L4 looks. The standard library built into `l4` is listed at its own place, for example `the stdlib embedded in this binary (22 modules, not among them)`, or `the stdlib embedded in this binary (skipped: JL4_LIBRARY_PATH is set)` when that variable is set. On the command line, `l4` also prints `Warning | [Import Resolution] Module not found: helpers`.

This is an error, not a warning: it fails `l4 check` and `l4 run` even when nothing in your file reads anything from the missing module. So does every other command that reads the file, `l4 render`, `l4 nlg` and the transpilers among them; [When nothing resolves](../libraries/resolution.md#which-commands-fail-on-it) has the list.

An `IMPORT` names a module that is neither a standard library nor a file `helpers.l4` in your project's root folder or beside the importing file.
This stops `l4 check`, `l4 run` and deploying, even if nothing from the module is used.

Capital letters count in a module name, so `IMPORT dayDate` does not find `daydate.l4`, on any computer.
When the name you wrote differs only in its capitals from a module L4 can see, the error has one more line, second, which names the spelling to use:

```
I could not find a module with this name: dayDate
Capital letters count in a module name: `dayDate` and `daydate` are different names. Did you mean `daydate`?
Nothing it defines is in scope here; names you expected from it are reported as undefined.
I have tried the following locations:
...
```

When several modules differ from your spelling only in capitals, the line lists them all: ``Did you mean one of: `DayDate`, `daydate`?``.
When a name differs by more than capitals, in a way some disks ignore, such as `ß` for `ss`, the line begins `Module names must match exactly, letter for letter:` instead.
The line never suggests the file you are in, and never a file whose name ends in `.L4` rather than `.l4`: no `IMPORT` can reach such a file until it is renamed, so it gets a line of its own.
When the only near match is the file you are in, as for `IMPORT foo` written in `Foo.l4`, the line says so instead: `` `foo` differs from `Foo`, the name of this file's own module, only in its capitals. If you meant this file, remove the IMPORT: a module cannot import itself, and a file's own definitions need no IMPORT. ``

When a file of the module's name is there but its name ends in `.L4` rather than `.l4`, as for `rates.L4` beside `IMPORT rates`, the error names that file and says to rename it, on a line after the one above when both apply:

```
I could not find a module with this name: rates
`IMPORT rates` cannot use `rates.L4`, because a module's file name must end in `.l4`, in small letters. To use that file, rename it to `rates.l4`.
Nothing it defines is in scope here; names you expected from it are reported as undefined.
I have tried the following locations:
...
```

When the capitals of the file's name are wrong as well, as for `Rates.L4`, the reason is ``a module's file must be named exactly `rates.l4`, and capitals count``.
When the name differs in more than capitals, as for `strasse.L4` and `` IMPORT `straße` ``, the reason ends `letter for letter` instead.
When several files qualify, the line names them all.
The line never names the file you are in.

**How to fix it:**

- Check the name. This is usually not the first error on screen: a failed import also produces one "I could not find a definition for the identifier" per name it was meant to supply, so read the top of the output. A name with a hyphen needs backticks: ``IMPORT `legal-persons` ``. `IMPORT` takes a module name, not a path: a folder in front of the name is ignored, with a warning ([A folder in front of a module name](#import-folder-ignored)).
- Check the capitals, and write the name exactly as the file spells it: `IMPORT daydate` for `daydate.l4`.
- If a file of the module's name ends in `.L4` rather than `.l4`, rename it to `daydate.l4`: no spelling of the `IMPORT` reaches it.
- Put your own module in the project's root folder or beside the file that imports it.
- If `JL4_LIBRARY_PATH` is set, the built-in standard library is not used at all, so that folder must hold every library you import, `prelude.l4` included.

[IMPORT](../libraries/README.md#import) describes module names and where they are found; [How IMPORT finds libraries](../libraries/resolution.md) gives the full search order for operators and library developers.

---

<a id="import-under-heading"></a>

### An IMPORT below a § heading

**Error:**

```
An IMPORT must stand before the first § heading of the file, and this one, IMPORT otherlib, stands below one, so it is not read.
The module otherlib is not looked for, and none of its names come in.
Move this IMPORT (line 5) to above the first § heading, which is on line 3, or delete it if that module is already imported there.
```

An `IMPORT` counts only above the first `§` heading of a file.
One written below a heading, at any depth, is not read: L4 does not look for the module it names, and none of that module's names come into the file.
The error is on the `IMPORT`, and it names the line to move and the line of the first heading.
L4 does not read the `IMPORT` where it stands, so the rule is the one the documentation has always given; what is new is that L4 now says so.
Before, it said nothing, and two things followed:

- A module that does not exist checked clean when its `IMPORT` was below a heading, because the `IMPORT` was never read.
- A name the author meant to take from that module could be found in another module instead, with no error. With `IMPORT helperlib` at the top and `IMPORT otherlib` below a `§` heading, a rule that read `` `twice of` `` used the one from `helperlib`, whichever the author had in mind.

An `IMPORT` lower down in a file with no heading above it is read, as it always was, and gets no error.
What counts is whether the layout puts the `IMPORT` inside a `§` section: one at the left margin after a section whose body is indented is back at the top of the file, and is read too.

The error stops the file as any error does: `l4 run` prints it and no results, so the `#EVAL` lines do not run.
`l4 deploy` checks a file as `l4 check` does and uploads nothing that fails, and the service refuses a new deploy of a bundle that holds such a file, and an update of a deployment to one.
A deployment that the service stored before this check existed, and that holds such an `IMPORT`, is not taken away when the service restarts: the service compiles the stored files as they are, without this error, and logs a warning for each such `IMPORT`, with the deployment, the file, the line and the module.
The `IMPORT` was never read, so the deployment answers as it did.
An update of that deployment to the same files, or a deploy of them under another name, is refused until the `IMPORT` is moved; the same files posted again under the same name are answered, as any identical post is, with the deployment as it stands.
`jl4-service --check-store` lists each such `IMPORT` beside the deployment that holds it, and the deployment is `ok` there.
The service's instance ledger runs such a deployment's sources as they were deployed, and is not stopped by the `IMPORT` either.
When no other module supplies a name that the `IMPORT` was meant to bring in, that name is reported as [not defined](#check-unknown-identifier) as well, and this error is the one to fix first.
A file that imports a file with this error is told so on its `IMPORT`, as for any [imported module with errors](#import-module-has-errors), and the error itself is reported in the file that has it.

Decided by Claude 2026-12-26, pending Meng's review: the other ways to treat an `IMPORT` below a heading, a warning, or reading it where it stands, were not chosen.

**How to fix it:** move the `IMPORT` to the top of the file, above the first `§` heading, one module per line.
If the module does not exist, the [Module not found](#import-module-not-found) error follows once the `IMPORT` is where it is read.

---

<a id="import-case-variant-skipped"></a>

### A file passed over because of its capitals

**Warning:**

```
`IMPORT math` did not use `Math.l4` beside the importing file, because capital letters count in a module name: `Math` and `math` are different names.
It used the standard library's `math` instead.
To use that file, change the IMPORT to `Math`, or rename the file to `math.l4`.
```

An `IMPORT` found a module, but a folder that L4 searches before the place it found it holds a file of that name in other capitals.
Capital letters count in a module name, so L4 did not use that file.
Here the `IMPORT` says `math`, the file beside it is `Math.l4`, and L4 used the standard library's `math`; a name that only `Math.l4` defines is then reported as undefined.
This is a warning: the file is still checked and run, with the module the `IMPORT` found.

When the file passed over is the file the `IMPORT` is in, as for `Math.l4` that writes `IMPORT math`, the warning says so, and offers no fix that would make the file import itself.

**How to fix it:**

- To use your file, write the `IMPORT` with the file's exact capitals, `IMPORT Math`, or rename the file to match the `IMPORT`.
- If you meant the module L4 used, nothing needs to change, but the warning stays until your file has a name that is not that module's in any capitals.

[Reading the resolver's output](../libraries/resolution.md#reading-the-resolvers-output) gives every wording of this warning and when it appears.

---

<a id="import-folder-ignored"></a>

### A folder in front of a module name

**Warning:**

```
This IMPORT is read as `helpers`: L4 ignores the folder `rules` in front of the module name, and looks for `helpers` where it looks for any module.
Importing from a folder is not built yet.
Write the IMPORT with the module name alone, `helpers`, and keep `helpers.l4` in the project's root folder or beside the importing file.
```

An `IMPORT` takes a module name, not a path, so ``IMPORT `rules/helpers` `` drops the folder `rules` and looks for a module named `helpers`, in the same places as `IMPORT helpers` would.
If there is a `helpers.l4` beside the importing file or in the project's root folder, that is the one used, even when another `helpers.l4` is in `rules/`.
If no module of that name is found, the [Module not found](#import-module-not-found) error follows, naming `helpers`.
This is a warning: a project that keeps all its modules in one folder still checks and runs as it did before the warning existed.

Importing from a folder is not built; [smucclaw/l4-ide#1036](https://github.com/smucclaw/l4-ide/issues/1036) tracks it.
Only a folder is reported: a name written with its extension, ``IMPORT `helpers.l4` ``, is also read as `helpers`, and gets no warning.
The web playground does not give this warning.

**How to fix it:**

- Write the `IMPORT` with the module name alone: `IMPORT helpers`.
- Keep the module in the project's root folder or beside the file that imports it.

---

<a id="import-cycle"></a>

<a id="import-self-import"></a>

### Import cycle

**Error:** `This IMPORT makes a ring of imports: a.l4 -> b.l4 -> a.l4.` or `A file cannot import itself.`

Files import each other in a ring, directly or through other files. L4 checks the files a file imports before the file itself, so a ring can never be checked. The error is on the `IMPORT` that closes the ring. Files that import a file in the ring get an error on that `IMPORT` too.
Nothing in a file on the ring, or in a file that imports one, is evaluated, as for [an imported module with errors](#import-module-has-errors).

**How to fix it:** move what both files need into a new file that both import, or remove an `IMPORT` the file doesn't use.

---

<a id="import-module-has-errors"></a>

### An imported module has errors

**Error:** `The imported module lib has errors (line 3: The second input of PLUS is expected to be of type)`, or `The imported module mid imports a module with errors.`, or `The imported module lib could not be checked; see the errors in it.`

The error is on an `IMPORT` line, and it points at an error in the module that line imports, or in one that module imports.
That error is reported in the module that has it too, on its own line, and that is where you fix it.

- The first form quotes the first line of the module's first error, and says which line of the module it is on.
  When there is no line to quote, it stops at `The imported module lib has errors`.
- The second form means that the module you import is fine itself, but a module it imports, directly or not, has errors, or does not exist.
  Follow the `IMPORT` lines down until you reach the module with the error.
  When that error is an `IMPORT` that finds no module, [nothing is stopped](#import-missing-below).
- The third form means that the module could not be read as L4 at all, usually because it does not parse.

**While this error is on an `IMPORT` in a file, nothing in the file is evaluated, with one exception.**
Its `#EVAL`, `#ASSERT` and `#TRACE` lines do not run, even a line that uses nothing from the broken module, such as `#EVAL 1 PLUS 1`.
The same holds for every file that imports this one, directly or not, since its `IMPORT` gets the second form of the error.
The exception is a second form that comes only from an `IMPORT` that finds no module, which stops nothing ([below](#import-missing-below)).

- `l4 run` prints the errors and no results, and exits with status 1.
  `l4 check` fails.
- `l4 trace` says that evaluation failed.
  `l4 explore` and `l4 batch` refuse the file, as they refuse a file that does not type-check, and print the errors.
- `l4 verify`, `l4 coverage`, `l4 prove` and `l4 lts` still report on the rules that don't use what has an error, and exit with status 1.
- The editor shows the errors and no new results for the file.
  A results panel that was open keeps the last results it had, as it does while a file has an error of its own.
  A decision graph of a rule in the file can still be drawn.
  Where the rule calls another rule, answering the graph's questions makes it say that evaluation failed: `A module this file imports has errors, so nothing is evaluated; the error on its IMPORT names it.`
- The REPL names the module when it loads the file, and again for each line you ask it to evaluate: ``This file imports `lib`, which has errors, so nothing is evaluated; `l4 check` on the file shows the errors.``
- A module that `:import` added in the REPL stops every line in the same way, and the REPL says so: `` `:import` added `lib`, which has errors, so nothing is evaluated; `:imports` lists what `:import` added, and `:reset` removes it. ``

What this does not cover:

- <a id="import-missing-below"></a>An `IMPORT` that finds no module gets a different error, [Module not found](#import-module-not-found), and it does not stop evaluation by `l4 run`, the editor or the REPL.
  The rest of that file is still evaluated there.
  So is a file that imports such a file, directly or not: its `IMPORT` still gets the second form of the error above, so `l4 run` exits with status 1, but its `#EVAL` and `#ASSERT` lines run.
  What stops evaluation is an error in a module (a type error, or a file that does not parse) or a ring of imports, in the file or in a module it imports.
- A command that writes something made from the file, and not only a verdict on it, refuses a file with an `IMPORT` that finds no module, or whose imports do not all check, as it refuses a file that does not type-check.
  These are `l4 export` in every format, `l4 nlg`, `l4 ontology`, `l4 state-graph`, `l4 trace`, `l4 lts`, `l4 explore` and `l4 batch` (with `--validate-only` too).
  Each prints the errors, writes nothing, and exits with status 1.
  `l4 verify`, `l4 prove`, `l4 coverage`, `l4 lint`, `l4 list-exports`, `l4 render`, `l4 deploy` and `l4 redeploy` also exit with status 1 on such a file, as they did before; `l4 render` still writes its document first.
  Only `l4 run`, the editor and the REPL go on evaluating the rest of the file; `l4 run` then exits with status 1.
- A bundle sent as a zip of files straight to the `/deployments` endpoint of jl4-service is still evaluated in one case.
  This holds for a service you run yourself and for Legalese Cloud, which accepts such a zip from a signed-in caller and passes it to the service as it is.
  When the only errors in a module its file imports are names that module reads and never declares, which the deploy tolerates, the service accepts the bundle and evaluates its functions.
  A function that reads nothing from that module answers as usual.
  A function that reads a name from it gets an error that names the module and what is wrong with it: `` `the answer` is defined in lib.l4, which is not evaluated, because it reads `flag` and never declares it. Declare it in lib.l4 and deploy again. ``
  `l4 deploy` and `l4 redeploy` refuse such a file before they upload anything, as [l4 deploy](../../tutorials/getting-started/l4-cli/deploy.md#what-happens) says, and the editor's **Deploy** stays off for it, as [Deploy your rules](../../tutorials/deploying-rules/exporting-rules-for-deployment.md#step-3-deploy) says.

**How to fix it:** fix the error in the imported module.
The file's `#EVAL` lines run again once every module it imports, directly or not, checks.

---

## Definitions and clauses

### A clause written like a rule with a word between its inputs

**Error:**

```
This clause is written the way a rule with a word between its inputs is written, like this one:

  c `costs` n

A rule written that way is one definition, so it cannot be split into clauses.
Write it once and tell the cases apart inside it with CONSIDER, or write the clauses with a name of their own first, one pattern for each input, as in DECIDE price Red 0 IS ...
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      n IS A NUMBER
GIVETH A NUMBER
c `costs` n MEANS n
Red `costs` 0 MEANS 1
```

**What went wrong:** A rule can be written with a word between its inputs, so that a call reads like a sentence: ``c `costs` n`` defines a rule, and ``Red `costs` 0`` calls it. This is called a **"mixfix"** rule. It is one definition, and L4 finds it by its word wherever it is called.
It has no clauses.
The last line looks like one more case of it, "when the colour is Red and the number is 0, the answer is 1", but it is not one.
A list of clauses is a different way of writing a rule: the rule's name comes first, then one pattern for each input (`DECIDE price Red 0 IS 1`).
A line with the word in the middle is the first kind, so L4 refuses it, once, at its first word, rather than read it as a clause of a rule named `Red`.

The same error appears when every line of the rule is written that way, with no one-definition form to compare with:

```l4
c `costs` 0 MEANS 0
c `costs` n MEANS n
```

There L4 recognises the form from the first word of the line being one of the `GIVEN` inputs (`c`), followed by a word that is none (`costs`).
That is how a rule with a word between its inputs begins. A clause begins with the rule's name instead, and a rule cannot be named like one of its own inputs.
This message begins "This clause begins with c, an input of the GIVEN, and then the word `costs`."

A line in the same form with a bare name for every input, and no literal, is not read as a clause, because nothing in it tells cases apart; it is read as a definition:

```l4
c `costs` n MEANS n
Red `costs` n MEANS 1
```

and is refused too, for the same reason. Its message begins "This definition is written the way the rule", shows the rule, and says which name in the line (`Red`) the `GIVEN` does not name.

**How to fix it:** Two ways, whichever reads better.

Write the rule once, and tell its cases apart inside it with `CONSIDER`:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      n IS A NUMBER
GIVETH A NUMBER
c `costs` n MEANS
  CONSIDER c
  WHEN Red THEN IF n EQUALS 0 THEN 1 ELSE n
  OTHERWISE n

#EVAL Red `costs` 0
```

or write the cases as clauses with a name of their own in front, one pattern for each input, in the order of the `GIVEN`:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      n IS A NUMBER
GIVETH A NUMBER
DECIDE price Red 0 IS 1
DECIDE price c n IS n

#EVAL price Red 0
```

The second way is called as `price Red 0`, not as ``Red `costs` 0``. Do not reuse the word of a rule that is written with a word between its inputs as the name of the clauses: in a file with both ``c `costs` n`` and a rule of clauses named `costs`, the call `costs Red 0` finds the one-definition rule.

**What this does not catch:** The check has to be able to see the rule. It sees a rule written with a word between its inputs when the file, or a file it imports, defines it in one piece; and it sees a line that begins with one of the `GIVEN` inputs followed by a word that is none.
Two shapes are not recognised.
A rule whose every line begins with a constructor, ``Red `costs` 0`` and ``Green `costs` n`` with no ``c `costs` n`` anywhere, is accepted as clauses of rules named `Red` and `Green`, and a call written ``Red `costs` 0`` does not find them.
A rule whose words come first, `` `tax on` x `item costing` y ``, written as clauses is still refused as having more patterns than the `GIVEN` names inputs ([Clauses with more or fewer patterns than the GIVEN names](#clauses-with-more-or-fewer-patterns-than-the-given-names)), in several messages.

**What is not refused:** a line whose `GIVEN` names an input where the rule has its word is an ordinary rule, however much it looks like the mixfix one.
Beside ``a `plus` b``, a rule `total plus y` with the `GIVEN` `plus` and `y` is a rule called `total` that takes two inputs, and so is ``decision `is eligible` `` when `` `is eligible` `` is one of its `GIVEN` inputs; the same goes for the clauses `DECIDE fee costs 0 IS 0` and `DECIDE fee costs n IS n` when the `GIVEN` names `costs`.
The definition lines are left alone, and the rules they define are called as usual, `total 3 4`.
Inside such a rule, the inputs mean themselves: the body `total plus y` uses the inputs `plus` and `y` ([Mixfix functions](../functions/README.md#mixfix-functions)).

---

<a id="check-clause-pattern-count"></a>

### Clauses with more or fewer patterns than the GIVEN names

**Error:**

```
Each clause of `g` has 2 patterns, but its GIVEN names 1 input.
A clause needs one pattern for each input the GIVEN names, in the same order.
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
GIVETH A NUMBER
DECIDE g Red   Red IS 1
DECIDE g Green c   IS 2
```

**What went wrong:** A rule written as a list of clauses takes its inputs from the `GIVEN` above the clauses, in order.
The first pattern in each clause is matched against the first input the `GIVEN` names, the second pattern against the second input, and so on.
Here each clause has two patterns, but the `GIVEN` names only one input, `c`, so L4 cannot tell which input each pattern is about.
The error appears once, at the first clause.
A clause body may still read an input the `GIVEN` names; L4 checks it against the type the `GIVEN` declares, so only a body that uses it as something else draws a second error.
L4 says nothing about missing or unused clauses until the counts agree.

A `GIVEN` that declares only a type, such as `GIVEN a IS A TYPE`, names no inputs, so clauses with patterns under it draw the same error, ending "its GIVEN names no inputs".

**How to fix it:** Name one input in the `GIVEN` for each pattern, in the order the patterns appear:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      d IS A Colour
GIVETH A NUMBER
DECIDE g Red   Red IS 1
DECIDE g Green d   IS 2
```

or give every clause one pattern for each input the `GIVEN` names.

A list of clauses with no `GIVEN` at all is allowed.
L4 then works out the type of each input from the patterns and the clause bodies, and where it has to name an input, as `l4 render` does, it calls them `input 1`, `input 2`, and so on.
Such clauses cannot be published with `@export`, even a single one; see [An @export of clauses with no GIVEN](#an-export-of-clauses-with-no-given).

---

<a id="lint-non-exhaustive-clauses"></a>

### Multi-clause DECIDE does not cover all cases

**Warning:**

```
This multi-clause definition does not cover all cases. The following clauses are still needed:

  DECIDE `price` Blue IS
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
GIVETH A NUMBER
DECIDE price Red   IS 1
DECIDE price Green IS 2
```

**What went wrong:** The clauses of `price` match `Red` and `Green` but no clause matches `Blue`, so `price Blue` would stop evaluation with an error. This is a **compile-time warning** (not an error); an editor underlines it from the first clause's name to the last's.

**How to fix it:** Add each listed clause and write its result after `IS`:

```l4
DECIDE price Blue IS 3
```

Or end the group with a clause that matches anything, written with the `GIVEN` name:

```l4
DECIDE price c IS 0
```

When the rule has only one clause, the first line reads "This clause does not cover all cases." instead.

**What the check reads.** Rules whose clauses match enumeration values or `TRUE`/`FALSE` are checked, and so are rules whose clauses match particular numbers or texts.

A number or a piece of text in a clause matches one value of its input, and there is no end of the other values.
So a rule whose clauses match particular numbers or texts is complete only with a clause written with the input's name, and the warning suggests that clause:

```l4
GIVEN n IS A NUMBER
GIVETH A STRING
DECIDE describe 0 IS "zero"
DECIDE describe 1 IS "one"
```

```
This multi-clause definition does not cover all cases. The following clauses are still needed:

  DECIDE `describe` n IS
```

The other inputs of the same rule are still analysed: a table keyed by a number and a `Tier` that has no clause for `Gold` is told so, for the keyed rows first, in the order the clauses first name the keys, and then for every other number.
The same goes for a number or a piece of text nested inside a pattern, as in `(JUST 1)` or `(Box 0)`: the clause for the other values is suggested with `` `_` `` in that place.
A suggested number is written as the first clause that names it spells it (`1.50`, `1_000`, every digit of `0.1234567890123456789`), and a suggested piece of text as L4 writes it, every printable character as it is (`"São Paulo"`) and a character that does not print escaped (`"tab\there"`).
An input declared under another name for a number, a piece of text or a date (`DECLARE Money IS A NUMBER`) is one to the check.
`EXACTLY` of a number, a piece of text, or a value of an enumeration is read as that value, and `EXACTLY` of the input's own name matches every input, as the bare name does.
Any other `EXACTLY`, such as `EXACTLY someConstant`, or `EXACTLY (m PLUS 1)` with `m` another input, compares the input with a value the check cannot name.
Where that input is a number, a piece of text or a date, at the top of the clause or inside a pattern as in `(Box (EXACTLY zero))`, the clause counts for nothing: it matches one value of the input for each value of the other inputs, and only the clause with the input's name covers the rest, which covers that one too.
Such a clause may still match some of the inputs the other clauses miss, so the warning then lists only what the clauses without a number or a piece of text leave open, with each input's name in its number and text positions; for a rule keyed only on numbers and texts, that is the one clause with every input's name.
With `two MEANS 2`, the clauses `DECIDE f 2 "b" IS 1`, `DECIDE f (EXACTLY two) s IS 2` and `DECIDE f 1 s IS 3` list ``DECIDE `f` n s IS`` alone, not `f 2 s`, which the second clause covers.
Where it is anything else, such as an enumeration or a record, it stops the check for the rule.
So does an `EXACTLY` whose expression mentions the input it is matched against, as `EXACTLY (n PLUS 0)` does for `n`, since such a clause may match any number of that input's values.
When there would be more than 64 clauses to list, a rule whose clauses name numbers or texts is told instead what the clauses without a number or a piece of text leave open; when every clause names one, that is the clause with every input's name alone, and a gap inside the table is not listed.
A rule whose clauses name no number or text gets no missing-clause warning past that cap, and neither does one whose shorter list is also longer than 64 clauses; a clause that is never used is reported either way.
A rule declared partial on purpose, with `@nonexhaustive` before its `GIVEN`, gets no missing-clause warning.
A rule of one clause whose check gives up gets the warning for a CONSIDER instead, listing the WHEN branches its clause does not cover; that warning stands down where the clause's does, for an `EXACTLY` it cannot read, so `DECIDE f (EXACTLY someColour) IS 1` on its own, with `c IS A Colour`, gets no warning at all.
A rule whose clauses match enumeration values only also gets no missing-clause warning when finding the clauses would take more than 10000 steps.

[Several clauses](../functions/DECIDE.md#several-clauses), under DECIDE, gives an example of each.

---

<a id="lint-unreachable-clause"></a>

### Clause that is never used

**Warning:**

```
This clause of `describe` is never used, and neither is the clause after it.
The clause above it matches every input, so `describe` never gets this far.
Move these clauses above that one, or remove them.
```

**What you wrote:**

```l4
DECLARE Status IS ONE OF Active, Suspended, Closed

GIVEN status IS A Status
GIVETH A STRING
DECIDE describe status IS "some status"
DECIDE describe Active IS "running"
DECIDE describe Closed IS "stopped"
```

**What went wrong:** A rule written as a list of clauses tries them from the top, and the first clause that matches is the one that applies. The first clause here matches every status, because its pattern is `status`, the name of the input itself. So `describe Active` is `"some status"`, and the two clauses below it are never reached. The warning appears once, at the first clause that cannot be reached, and says how many more follow it.

A pattern that is not a value of its input's type is a new name, such as `other`, or `Gren` where `Green` was meant, and a new name matches anything too.
The clauses after such a clause get a second form of the warning, which names it:

```
This clause of `colour` is never used, because the clause above it with the new name `Gren` matches every input.
`Gren` is not a value of its input's type, so it is a new name, and a new name matches anything.
If you meant a value, correct the spelling; if you meant to match anything, move that clause below the others.
```

This form is given in rules that match numbers or text too.
It is not given when a pattern of the rule does not fit its input's type, and not for a new name inside a larger pattern: after `(JUST Gren)`, a clause for `(JUST Blue)` gets the third form below instead.
When the new name is very close to a value that no clause matches, as `Gren` is to `Green`, a hint at the pattern says so as well.

A third form, "Every input it matches is already matched by a clause above it", is for a clause that repeats an earlier one, or that is covered by a larger pattern above it.
It is given for numbers and text too: `1` and `1.0` are the same number, so `DECIDE h 1 IS "one"` followed by `DECIDE h 1.0 IS "one point zero"` draws it, and so does a repeated code in a table keyed by text, or a clause after `EXACTLY n` where `n` is the input's own name.
It is not given when the check stands down for an `EXACTLY` it cannot read (see [Non-exhaustive pattern match](#non-exhaustive-pattern-match)).

A clause that is never used is still checked against the rule's `GIVEN` and `GIVETH`, so a mistake inside it, such as a misspelt name or an answer of the wrong type, is still reported.

**How to fix it:** Put the clauses for particular cases first and the clause that matches anything last, or remove the clause that can never be reached.

---

<a id="lint-misplaced-annotation"></a>

### An @export or @desc where nothing uses it

**Warning:**

```
This @export is between the GIVETH and the DECIDE of `the bonus`, where it is not used.
A rule takes its @export from above its GIVEN only.
Move it there, or remove it.
```

**What you wrote:**

```l4
GIVEN `the salary` IS A NUMBER
GIVETH A NUMBER
@export the bonus that an employee is paid
DECIDE `the bonus` `the salary` IS `the salary` TIMES 0.1
```

**What went wrong:** An `@export` publishes a rule, and an `@desc` describes a rule, a type or an input, but only from certain places.
Between a rule's `GIVETH` and its name is not one of them, so the rule above is not published.
The rest of the file is read as usual.

The first line of the warning says where the annotation stands.
It can also be in a rule's body, inside a `DECLARE` or an `ASSUME`, at the end of a definition's last line, above or inside a directive such as `#EVAL`, inside an input or a field, above the `GIVEN` of a heading, above a heading or an `IMPORT` or at the end of its line, below the last definition of the file, at an input or a field (an `@export`), or above something but indented more than it.
An `@nonexhaustive` in such a place gets the same warning.

Earlier versions of L4 gave no warning, and could give the annotation to the next definition.
If a rule that you did not mark is no longer published, look for this warning above it in the file.

**How to fix it:** Move the annotation to the place that the warning names, or remove it.
Here it goes above the `GIVEN`:

```l4
@export the bonus that an employee is paid
GIVEN `the salary` IS A NUMBER
GIVETH A NUMBER
DECIDE `the bonus` `the salary` IS `the salary` TIMES 0.1
```

- **For a rule:** above its `GIVEN`. If it has no `GIVEN`, above its `GIVETH`, and if it has neither, above the line with its name.
  A `GIVEN` that comes first below a `§` heading and is indented more than it belongs to the heading. The rule begins below it, and so does the place for its annotation.
- **For a type:** an `@desc` goes above its `DECLARE`, or above its `GIVEN` if it has one, and not at the end of the line with `HAS`. A value of a type, such as `Red` in `IS ONE OF Red, Green`, takes none.
- **For an input, or a field of a type:** an `@desc` goes on the line above it, beginning exactly where the input or the field does, or at the end of its last line.
  At the end of a line with several inputs, it is the last one's.
  Above the line of a rule's `GIVEN`, beginning where the `GIVEN` does, it is the rule's. Above the `GIVEN` of a heading, such an `@desc` is nobody's, and gets this warning.
- **For a definition in a `WHERE` or a `LET`:** an `@desc` goes above it, as for a rule. Such a definition cannot be published.

On a line of its own an annotation is for what stands below it, never for what stands above it.
It must begin no further right than the line below it does, or exactly where the thing it is for begins.
In this type both descriptions are indented more than the fields, as if they were for the field above.
L4 uses neither, and gives a warning at both:

```l4
DECLARE Parcel HAS
  weight IS A NUMBER
    @desc the weight in kilos
  height IS A NUMBER
    @desc the height in metres
```

Of two annotations at one input, field or rule, only one is used, and there is no warning about the other.
An input of a function that is written in place, as in `GIVEN x IS A NUMBER YIELD x PLUS 1`, takes none.

Above the second or a later clause of a rule written as clauses, the warning is [another one](#annotation-above-a-later-clause).

---

<a id="lint-misplaced-clause-annotation"></a>

### Annotation above a later clause

**Warning:**

```
This @export is above the second clause of `colour code`, where it is not used.
A rule written as clauses takes its @export from above its GIVEN only.
Move it there, or remove it.
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green

GIVEN c IS A Colour
GIVETH A NUMBER
DECIDE `colour code` Red IS 1
@export the green code
DECIDE `colour code` Green IS 2
```

**What went wrong:** A rule written as clauses is one rule, and its annotations are written once, where a rule written as one definition has them.
An `@export` between two clauses does not publish the rule, a `@desc` there does not describe it, and an `@nlg` there is not used when the rule is put into words.
The warning appears once at each such annotation.
An `@export` or an `@desc` elsewhere inside the rule, such as between the `GIVETH` and the first clause, gets [the warning for any rule](#an-export-or-desc-where-nothing-uses-it) instead.

Definitions that share a name but are told apart by their types, such as `DECIDE show n IS n + 1` followed by `DECIDE show b IS b AND TRUE`, are separate definitions rather than one rule, and each keeps the annotations above it, so they draw no warning.

**How to fix it:** Move the annotation to where the rule's own annotations go, or remove it.
An `@desc` or `@export` goes above the rule's `GIVEN`, or above its first clause if it has no `GIVEN`.
An `@nlg` goes on the line above the first clause.

---

<a id="lint-clause-arity-changed"></a>

### A definition after clauses that is not another clause

**Warning:**

```
This definition of `f` is not another clause of the clauses above it.
Each of those has 1 pattern, and this one has 2 inputs, `Red` and `Blue`, so it is a separate rule, and what follows its name is the names it gives its inputs, not patterns.
If it is meant as another clause, give it as many patterns as the others have; if it is a rule of its own, give it a GIVEN of its own.
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
GIVETH A NUMBER
DECIDE f Red IS 1
DECIDE f c IS 2
DECIDE f Red Blue IS 3
```

**What went wrong:** Clauses that follow one another are gathered into one rule when they have the same name and the same number of patterns after it.
The first two clauses have one pattern each, so they are one rule.
The third has two, so it is not a clause of that rule: it is a rule of its own that takes two inputs and calls them `Red` and `Blue`, whatever else those words mean elsewhere.
It checks, and `f Green Red` gives 3, where a reader of the three lines might have expected L4 to be looking for the colour Red and the colour Blue.
The warning appears once, at the name in the definition, and only for a definition that has no `GIVEN` of its own and follows a rule written as clauses directly.

**How to fix it:** If the line was meant as another clause of the rule above, give it as many patterns as the clauses above have (here, one).
If it is a rule of its own, say so with a `GIVEN` of its own, which also gives its inputs their types:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
      d IS A Colour
GIVETH A NUMBER
f c d MEANS 3
```

---

### Unknown annotation

**Warning:**

```
Unknown annotation `@exprot`: this version of L4 does not know it, so it is ignored, along with the rest of its line. Did you mean `@export`?
```

When the name is not close to a known one, the last sentence lists the annotations this version knows instead.

**What you wrote:**

```l4
@exprot what the rule works out
GIVEN n IS A NUMBER
GIVETH A NUMBER
DECIDE `add one` n IS n + 1
```

**What went wrong:** An `@` and a name that L4 has no annotation for is read as a comment: it and the rest of its line are ignored, and the rest of the file is checked as usual.
It is a warning, not an error, for two reasons.
A file written for a newer version of L4 can use an annotation this version lacks and still be opened, checked and highlighted.
And a misspelt annotation is better flagged than silently dropped, since here the rule is not published and nothing else says so.

A newer annotation that changes what a rule means is not applied by a version that does not know it, so the warning is the only sign that it was left out.
A known annotation that lacks the form it needs is not this warning; it has [its own](#malformed-annotation).
An `@` that is not followed by a letter is still an error.

**Where you see it.** `l4 check` and `l4 run` print it, and so does the editor, as a warning on the line. The browser editor shows such a line like a comment and does not show the message, so `l4 check` is where to see it. `l4 batch` prints it on its standard error, as `file:line:column: message`, for the file you name (not for the modules it imports). `jl4-service` is the exception, on purpose: a deployment is what the service publishes, and a misspelt `@export` is a rule that is silently not published, so **a deployment that holds such a line is refused**, with the same message and its line and column in the file, and a service that is older than the file it is given refuses it for the same reason: it cannot honour the annotation, and the message names it. This is what the service always did with such a line, as a lexer error, so nothing already stored can hold one, and a restart refuses nothing it accepted before.

**A name that begins with a known annotation's is not this warning.** `@exports` is `@export` followed by the text `s`, and `@descr` is `@desc` followed by `r`, as they always were, so neither is unknown and neither is warned about. An `@exports` does not publish a function.

**How to fix it:** Correct the spelling, as the message suggests, or update L4 if the annotation is a newer one, or remove the line.

---

### Malformed annotation

**Warning:**

```
Malformed annotation `@lang`: it needs a language code after a space, such as `@lang en` (letters, digits and hyphens), so this line is ignored.
```

**What you wrote:**

```l4
@lang
```

or `@lang` followed by a tab, or by a language code with a non-ASCII letter.

**What went wrong:** `@lang` names the module's language, and it needs a language code after a space.
Without one, L4 cannot use the line, so it ignores it, as it ignores an [unknown annotation](#unknown-annotation), and the module's language is what it would be with no `@lang` at all.
It is a warning, not an error, so the rest of the file is still checked and highlighted.
`@lang` and `@modals` are the only annotations that can be malformed; every other accepts a bare herald, a trailing space, a tab and a non-ASCII letter after it.
The one exception is a tab after `@nonassertable`, which takes nothing after it: that tab is outside any annotation text, and is a [tab character](#a-tab-character) error.

**How to fix it:** Write the language code after one or more spaces, in letters, digits and hyphens: `@lang en`, `@lang he`.

A line `@modals` that cannot be read is ignored the same way, and every modal prints its default word:

```
Malformed annotation `@modals`: it needs one or more slot=word pairs after a space, such as `@modals must=shall must-not="shall not"` (the slots are must, must-not, may and shall, each at most once; a word is letters, marks, apostrophes and hyphens, at most 40 characters), so this line is ignored.
```

It is ignored whole, never half read: a slot this version does not know, a slot written twice, a word with a digit or a symbol in it, a quote that never closes and text after the pairs that is not a `--` comment each make the line malformed. See [Modal words](../syntax/modals.md).

---

<a id="eval-infinite-loop"></a>

### Infinite loop detected

**Error:** `Infinite loop detected while trying to evaluate: x PLUS 1`

```l4
x MEANS x + 1
#EVAL x
```

To find `x`, L4 needs `x + 1`, which needs `x` again. L4 notices this for a value defined in terms of itself and stops with this error.

A function that calls itself with new inputs, and never reaches a case that stops, is not caught as a loop.
If each call waits for the next one's answer, as in `1 + f (n + 1)`, L4 stops a million calls deep with `Stack overflow: Recursion depth of 1000000 exceeded.` (set `JL4_MAX_FRAME_DEPTH` to change the limit); in a line that collects a trace, such as an `#EVALTRACE`, the step count stops it sooner, at 100,000 steps.
If the call is the last thing the function does, as in `f n MEANS f (n + 1)`, it is caught differently: see [It took more than so many steps](#it-took-more-than-so-many-steps).

**How to fix it:** If you meant recursion, give it a case that stops:

```l4
GIVEN n IS A NUMBER
GIVETH A NUMBER
factorial n MEANS
    IF n <= 1 THEN 1
    ELSE n * factorial (n - 1)

#EVAL factorial 5
```

If you did not, you probably meant another name on the right-hand side.

---

<a id="eval-too-many-steps"></a>

### It took more than so many steps

**Error:** `I stopped evaluating: it took more than 10000000 steps, counting each function applied and each contract handed the events.`, then `The last step was in`, the name of the function or rule, and its place in your file; when that place is in a file yours imports, such as the prelude, the message gives the place alone (`the definition at`). In `l4 batch` the place is in the copy of your file that L4 lays out for each row (`myfile.l4.batch2.l4`), so its line numbers are not your file's.

```l4
GIVEN n IS A NUMBER
GIVETH A NUMBER
countDown n MEANS
    IF n EQUALS 0 THEN 0
    ELSE countDown (n - 2)

#EVAL countDown 5
```

`countDown` stops when `n` is 0, but counting down by 2 from 5 goes 3, 1, -1, and never meets 0. Each call starts afresh rather than waiting on the one before, so L4 cannot see a loop the way it does for [Infinite loop detected](#infinite-loop-detected); it counts instead. One `#EVAL`, `#ASSERT` or `#TRACE` may take at most 10,000,000 steps, and past that it stops with this error. A step is a function written in L4 being applied, or a contract (an obligation, an `EVERY`, a `RAND` or `ROR`, a `FULFILLED` or a breach) being handed the events to check, so a `HENCE` or `LEST` that leads back to itself counts too, even when it applies no function.

The count is of steps, not of time, so the same file stops at the same place on every computer. Only the line that went over the limit stops: the lines after it still run, and `l4 run` exits with an error. In `l4 batch` that row fails, as a row with any other error does. Every `l4` command that works out values counts, and so do the REPL and the editor; the commands and the REPL take `--max-steps N` to set the limit to N, and `--max-steps none` to remove it.

Working out a recorded value for the `Ledger:` block, after the line has its answer, is not counted: it has a limit of its own, and a value that goes past it shows `<could not be evaluated: showing this value took more than … steps>` in its place.

The count limits how long a line runs, not how much memory it uses. A function that passes along a value it never looks at, such as `countUp n MEANS countUp (n + 1)`, where nothing reads `n`, keeps every one of those values, and can run out of memory long before it reaches the limit. `l4 prove`, `l4 lts` and `l4 explore` stop such a line when it uses more than 2048 MB of memory, and their `--max-memory-mb` changes that. The `--max-eval-memory-mb` option of `l4 run` stops it sooner: see [Stopping a line that runs too long](../../tutorials/getting-started/l4-cli/run.md#stopping-a-line-that-runs-too-long).

An `#EVALTRACE`, and a `:trace` or `:traceascii` line in the REPL, keeps a record of every step for its trace, so it may take at most 100,000 steps: `#EVALTRACE countDown 5` stops at `more than 100000 steps`, and its message adds `This one collects a trace, which keeps a record of every step, so it has a lower limit than the 10000000 steps of one that collects none.` `--max-steps N` sets both limits to N.

**How to fix it:** Make sure the function reaches its stopping case from every input: test with `AT MOST 0` rather than `EQUALS 0` when the input can step past 0. If the function does stop, but only after more than 10,000,000 steps (100,000 for one that collects a trace), the work is too big for one evaluation: split it into smaller questions, or raise the limit with `--max-steps`.

---

<a id="eval-not-evaluated"></a>
<a id="eval-over-time-limit"></a>
<a id="eval-over-memory-limit"></a>

### Not evaluated because the run stopped

**Error:** `I did not evaluate this: the run stopped at`, the place of an earlier line, and the limit it went over: `took longer than 10 seconds (--eval-timeout)` or `allocated more than 500 MB (--max-eval-memory-mb)`.

You asked `l4 run` or `l4 batch` for a time or memory limit, and an earlier `#EVAL`, `#ASSERT` or `#TRACE` went over it. That line says `I stopped the run`, and every line after it carries this message instead of an answer: none of them was worked out, so none of them is wrong. The earlier line can be in a file this one imports: L4 works out an imported file's lines too, though `l4 run` prints only this file's. When no line of this file says so, `l4 run` says on its error output where the run stopped. `l4 batch` stops at that row, even with `--continue-on-error`, and says on its error output which row it was and where the run stopped; an imported file's own line is worked out with every row, so it stops the batch at row 1.

**How to fix it:** Fix the line that stopped the run, or give it a larger limit; see [Stopping a line that runs too long](../../tutorials/getting-started/l4-cli/run.md#stopping-a-line-that-runs-too-long).

---

## Assumed terms and refusals

Some names stand for facts that are supplied for each case, and some cases a rule declines to answer.

### ASSUME is being retired

**Warning:**

```
ASSUME is an older way of introducing a name, and it is being retired.
Nothing is broken: the file still checks, runs and exports as before.
This one leaves

  `age`

open for somebody outside the file to supply. Say that
with a GIVEN indented under the heading of the section whose rules
read it (add a § heading if the file has none):

  § <heading>
      GIVEN age IS A NUMBER

(If this ASSUME instead marked a case the rules cannot answer, that is
REFUSE "<the reason>" -- see doc/reference/control-flow/REFUSE.md.)

The manual explains the move: doc/reference/types/ASSUME.md.
```

The suggested `GIVEN` line never carries a `TYPICALLY` across, because `TYPICALLY` has been removed ([TYPICALLY has been removed](#typically-has-been-removed), and [Defaults without `TYPICALLY`](../types/defaults-without-typically.md#5-an-assume-with-a-typically)): an `ASSUME`'s default was checked and kept, but no run took it, so the line without it is the one that keeps every answer the file gives.
The clause on the `ASSUME` draws its own error, which says to delete it.

`l4 check` and `l4 run` print the warning under a `Severity: DiagnosticSeverity_Warning` header and still exit 0. In the editor it is a warning, not an error, and the declared name is marked as deprecated (most editors strike it through).

**What you wrote:**

```l4
ASSUME age IS A NUMBER

DECIDE `is adult` IF age >= 18
```

**What went wrong:** Nothing is broken. The file still checks, runs and exports exactly as it did, and it will until the keyword is removed. (The exception is an `ASSUME` with no type written: a published rule that reads one is [an error](#an-export-that-reads-an-assume-with-no-type), and the warning's second line says so instead: `Retiring it breaks nothing, but an @export cannot read this one while it has no type.`) `ASSUME` was one keyword doing four unrelated jobs, three of which the warning can tell apart from the shape of the declaration alone ([ASSUME](../types/ASSUME.md) has the table). The warning reads that shape and names the spelling that replaces it:

- _A fact to be supplied for each case_ (`ASSUME age IS A NUMBER`, or a rule defined elsewhere, `ASSUME rate IS A FUNCTION FROM NUMBER TO NUMBER`): a [section `GIVEN`](../syntax/section-given.md), indented under the heading of the section whose rules read it. The suggested `GIVEN` line is pasteable as written; it leaves a `TYPICALLY` default off, and spells the function type out when the `ASSUME` wrote its inputs on the head (`GIVEN n IS A NUMBER` above ``ASSUME `is large` n IS A BOOLEAN`` becomes ``GIVEN `is large` IS A FUNCTION FROM NUMBER TO BOOLEAN``). That rewrite is safe for an export: since 2026-09-08 a published rule refuses to read an assumed rule in _either_ spelling ([the entry above](#an-export-input-that-is-a-rule-not-a-value)), so moving between them cannot cost you an export. It is a respelling, and no answer changes: the line leaves the `TYPICALLY` off, which the `ASSUME` never used ([Defaults without `TYPICALLY`](../types/defaults-without-typically.md#5-an-assume-with-a-typically)). Where the type cannot be written down at the destination — it names a type variable the `ASSUME` declared for itself with `GIVEN a IS A TYPE`, or an input was written without a type — the line shows a `<type>` hole for you to fill in. An `ASSUME` inside a `WHERE` has no section to move to, so the message offers the rule's own `GIVEN` instead; an `AKA` on the `ASSUME` is named, since a `GIVEN` cannot carry one; and a `@desc` or `@ref` above it is mentioned, since it moves with it.
- _A kind of thing with no stated parts_ (`ASSUME Person IS A TYPE`): a [`DECLARE Person`](../types/DECLARE.md#opaque-types) with nothing after the name — what the DECLARE page calls an **"opaque type"**, a type that is named but not described. That message ends "The manual explains the move: doc/reference/types/DECLARE.md, under Opaque Types".
- _A name that could be of any type_ (`GIVEN a IS A TYPE` followed by `ASSUME gap IS AN a`, with no inputs): no value can ever be supplied for it, so that message offers [`REFUSE`](../control-flow/REFUSE.md) alone and ends "The manual explains the move: doc/reference/control-flow/REFUSE.md." An `ASSUME` with no type written at all (`ASSUME w`) is a different case: the message asks you to write the type in, on a `GIVEN` line with a `<type>` hole.

One export is different.
`l4 export dmn` and `dmn-md` write nothing for a model that would name an `ASSUME` declared in an imported file, because no input would stand behind the name (see [DMN and BPMN](../../exports/dmn-bpmn.md#what-they-consume)).

**How to fix it:** Move the declaration under the heading of the section whose rules read it, and indent it past the `§`:

```l4
§ `Adults`
    GIVEN age IS A NUMBER

DECIDE `is adult` IF age >= 18
```

The warning is given once per `ASSUME`, on the declared name (for an infix pattern such as ``ASSUME a `plus` b IS A NUMBER``, that is the keyword `plus`). A `GIVEN` under a section heading never draws it — not even when an `ASSUME` in the same section happens to share its name.

---

<a id="check-typically-removed"></a>
<a id="lint-deprecated-typically"></a>

### TYPICALLY has been removed

**Error:**

```text
TYPICALLY has been removed from L4. Write the usual value in the rule instead, or require the input.
This one gave the input `grace` of `with grace` the standard value 14.
Take the input as MAYBE and write the usual value in the rule with a CONSIDER that has a WHEN NOTHING THEN <value> branch and a WHEN JUST v THEN v branch, each on its own line (the page has one); every call then passes JUST <value> or NOTHING. Or delete the clause and let every caller give a value.
https://github.com/legalese/l4-ide/blob/unstable/doc/reference/types/defaults-without-typically.md
```

**What you wrote:**

```l4
GIVEN grace IS A NUMBER TYPICALLY 14
      base  IS A NUMBER
GIVETH A NUMBER
`with grace` MEANS base PLUS grace
```

**What it means:** `TYPICALLY` gave an input or a field a standard value that a case could leave out.
The word has been removed, so each use is an error with the code `check/typically-removed`, once for each `TYPICALLY` clause: on an input of a rule, of a section `GIVEN` or of a function written `GIVEN ... YIELD`, on a field of a record, on a field of an enum constructor that carries data, and on an `ASSUME`.
The error is four lines, and no more, whatever the use: the first says that the word has been removed, the second says which use it is, the third says what to write there, and the fourth is the address of the manual page, alone on its line.
It is under the words `TYPICALLY 14`, not under the whole input.
The words are still read, so that an old file gets this explanation and not a parse error, and the rest of the file is checked as if the standard value had been kept, so nothing after the clause is hidden.
The code of the warning that this error replaced, `lint/deprecated-typically`, is retired and is never used again.

The third line depends on the use:

- _An input of a rule or function:_ take the input as `MAYBE` and write the usual value in the rule, or delete the clause and let every caller give a value.
- _An input of a section (a heading):_ a heading can no longer give a value that a call may override; write it as a plain definition (`name MEANS <value>`), which no call can override, or make it an input of each rule that needs it.
- _A field of a record or of an enum alternative:_ delete the clause and write the field wherever a value of this type is built; a record that leaves a field out is refused.
- _An `ASSUME`:_ delete the clause; a run never took an `ASSUME`'s default as the fact's value, so no answer changes.

What each replacement changes is not in the error: [Defaults without `TYPICALLY`](../types/defaults-without-typically.md) gives a recipe for each use, says what changes and what does not, and says which uses have no replacement.
The address in the error is the file on `unstable`, until the page is on `main`.

A section `GIVEN`'s clause is reported once, where it is written.
The source that `l4 batch` and the service check for each case is your source, printed again, with a wrapper written by a tool after it; the wrapper declares its inputs' defaults with a `TYPICALLY` of its own, and that draws no error there.

**How to fix it:** Follow the recipe on the manual page for the use the second line names, then remove the `TYPICALLY`.

---

<a id="check-withal-removed"></a>
<a id="lint-deprecated-withal"></a>

### WITHAL has been removed

**Error:**

```text
WITHAL has been removed from L4. Write out every field of the record instead.
This one built `Paint` from the standard value of every field.
Write every field of the record out (Type WITH field IS value, other IS value) where WITHAL stood.
https://github.com/legalese/l4-ide/blob/unstable/doc/reference/types/defaults-without-typically.md
```

**What you wrote:**

```l4
DECLARE Paint
  HAS coats IS A NUMBER TYPICALLY 2
      rush  IS A BOOLEAN TYPICALLY FALSE

GIVETH A Paint
`stock paint` MEANS Paint WITHAL
```

**What it means:** `Paint WITHAL` built a `Paint` with the standard value of every field that had a `TYPICALLY`.
`WITHAL` has been removed with `TYPICALLY`, so each use is an error with the code `check/withal-removed`, under `Paint WITHAL`, with the same four lines as the one for `TYPICALLY`.
The file above draws three errors: one for each field's `TYPICALLY` ([TYPICALLY has been removed](#typically-has-been-removed)) and one for the `WITHAL` that read them.
The code of the warning that this error replaced, `lint/deprecated-withal`, is retired and is never used again.

**How to fix it:** Write the record out, `Paint WITH coats IS 2, rush IS FALSE`, where `Paint WITHAL` stood.
[Defaults without `TYPICALLY`](../types/defaults-without-typically.md), recipe 2, writes the standard value out once and builds the variants of it with `BUT WITH`.

---

### Needed the value of an assumed term

**Error:**

```
I could not continue evaluating, because I needed to know the value of
  rate
but it is an assumed term.
```

**What went wrong:** The rule you evaluated reads a name that stands for a fact to be supplied for each case, and nothing supplied it for this run. Two spellings produce that kind of name: a section `GIVEN`, indented under a `§` heading, and, in older files, a module-level `ASSUME` (deprecated). Both are blanks in the rule rather than values, and the answer depends on the blank. The message names, one per line, each blank evaluation reached and needed before it stopped, and a field of a blank record by its path, such as `` `the applicant`'s age ``. A blank it never reached is not named: `#EVAL IF x THEN y ELSE FALSE` names only `x`, though `y` may be needed once `x` is known. Nor is one it would have reached after giving up: working a rule out over a blank may take at most 250,000 steps, and ``#EVAL x OR ((`count up from` 0 EQUALS 20000) OR y)``, which takes more, names only `x`. A directive that stops this way makes `l4 run` exit non-zero.

Evaluation carries a blank along where it can: a comparison (`EQUALS`, `GREATER THAN`, `LESS THAN`, `AT LEAST`, `AT MOST`), `PLUS`, `MINUS` and `TIMES`, and a field of a blank record are worked out in terms of the blank, and `AND`, `OR` and `NOT` combine such answers, so `x AND FALSE` is `FALSE` whatever `x` is. `DIVIDED BY`, `MODULO`, `EXPONENT` and the one-input built-ins such as `FLOOR` and `ROUND` stop at the blank instead, so `(n DIVIDED BY 2 GREATER THAN 1) AND FALSE` waits for `n` where `(n TIMES 2 GREATER THAN 1) AND FALSE` is `FALSE`. So does a field of a blank whose type is declared `IS ONE OF` several kinds, since it may be a kind without that field. It stops when the directive's answer still depends on the blank, and also wherever it would have to choose by the blank's value: to test it with `IF` or `CONSIDER`, to turn it into text with `AS STRING`, `TOSTRING` or `JSONENCODE`, or as the answer, day by day, of `EVER BETWEEN`, `ALWAYS BETWEEN`, `WHEN LAST` or `WHEN NEXT`. A `CONSIDER` stops even when it has an `OTHERWISE` branch, if a branch before the `OTHERWISE` could still match depending on the blank: `OTHERWISE` is not taken just because the blank is there, since the blank could be any value (see [CONSIDER](../control-flow/CONSIDER.md#otherwise)). An `#EVAL` whose answer _is_ the blank, such as `#EVAL rate`, or `#EVAL TRUE AND eligible` with `eligible` a blank, stops the same way rather than print the name as though it were the answer. A rule that only carries the blank along gives its answer with the name in it: `#EVAL LIST rate, 6` prints `LIST rate, 6`.

An answer that is waiting for a blank is not an error, and the tools say so, each in its own way:

| where           | what it shows                                                                                                                                                                                                                                                                                                               |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `l4 run`        | the message above, and the run exits non-zero                                                                                                                                                                                                                                                                               |
| `l4 run --json` | an `#EVAL` gets `"kind": "undetermined"`, with `"needs"`, the list of blanks it waits for, each spelled as the message spells it, and `"message"`; an `#ASSERT` keeps `"kind": "assertion"` with a null `"value"` and the two under `"undetermined"`                                                                        |
| `l4 batch`      | the row's `"status"` is `"undetermined"`; the batch does not stop on it, and exits non-zero once every row has run                                                                                                                                                                                                          |
| `jl4-service`   | a single evaluation answers with the message above, as the `422` it has always been, and an MCP tool with an error whose text is that `422`'s body; a batch keeps the case in `"cases"` with an `"@error"` carrying the message, and counts it in the summary's `"casesIgnored"`; every response says `"report": "default"` |

**How to fix it:** Decide which of three things you meant.

- _The fact genuinely varies from case to case._ Supply it from outside the file. `l4 batch rules.l4 --inputs cases.json` fills each blank from the case it is given, as do `jl4-service` and the web form generated from an `@export`ed rule; the published list of facts asks for exactly the blanks that rule reads, directly or through any rule it relies on, and requires every one of them.
- _The fact is fixed for everyone._ Define it instead of leaving it open — `` `rate` MEANS 0.2 `` — and it stops being a blank.
- _You only wanted to see the rule's shape._ Use `#CHECK`, which reports the type without evaluating anything, rather than `#EVAL`.

- _You want to try the rule on one case, inside the file._ Name the blank with `WITH` at the directive: `#EVAL isAdult WITH age IS 25` supplies a section `GIVEN` called `age` to the rule and to everything it relies on, and `#ASSERT isAdult WITH age IS 25` does the same for a test. This works only for a section `GIVEN`, not for an older `ASSUME` — written against one of those, the same line reports a check error, that `isAdult` is being given named inputs but is not a function, which is a sign the file wants migrating. A value written _before_ the `WITH`, as in ``#EVAL `tax on` 100 WITH rate IS 0.2``, does not parse (`unexpected WITH`): supply every input by name, or none.

See [The section `GIVEN`](../syntax/section-given.md) and [ASSUME (deprecated)](../types/ASSUME.md).

---

### Refusal reported instead of a result

**What you see:**

```
Result:
  The model refuses to answer:
    no Regulation Crowdfunding figure exists before commencement on 2016-05-16
```

**This is not an error.** Evaluation reached a `REFUSE`, which is how the author of the encoding says that the model does not cover this case. The sentence you are reading is theirs. It is not zero, not FALSE, and not "unknown": nobody is missing a fact, and nothing crashed. It is a claim about the encoding, not about the law.

**Where it came from:** search the file for the message. It is a string literal in a `REFUSE`, by house style inside one named definition whose name says the same thing, with an `@ref` above it giving the reason. `TBD`, the drafting placeholder from the prelude, is itself a `REFUSE`, and is not reported any differently from one written out by hand, so the message is what tells you which you have.

**What to do about it:** If the case ought to have an answer, the encoding has a gap, and filling it is a drafting job. There is nothing to deal with a refusal with and nothing to default it to: no `IF`, `CONSIDER`, `AND`/`OR`, `WHERE` or `LET` in any later rule can observe a refusal or turn it into an answer, so only the boundary — the directive, the command-line interface (CLI), the API, the form — ever sees one. If declining _is_ the right answer for this case, record that with `#ASSERT REFUSED`, so a later edit that quietly starts answering it is caught. See [REFUSE](../control-flow/REFUSE.md).

---

## Pattern matching

<a id="lint-non-exhaustive-match"></a>

### Non-exhaustive pattern match

**Warning:**

```
The following branches still need to be considered:

  WHEN Suspended THEN
```

```l4
DECLARE Status IS ONE OF Active, Suspended, Closed

GIVEN status IS A Status
GIVETH A STRING
describe status MEANS
    CONSIDER status
    WHEN Active THEN "running"
    WHEN Closed THEN "stopped"
```

The branches of the CONSIDER do not cover every value of its type. The file still runs, but evaluating the CONSIDER on a value with no branch stops with an error (see [Non-exhaustive patterns at runtime](#non-exhaustive-patterns-at-runtime)).

**How to fix it:** Add the branches the warning lists, or an OTHERWISE for everything else:

```l4
DECLARE Status IS ONE OF Active, Suspended, Closed

GIVEN status IS A Status
GIVETH A STRING
describe status MEANS
    CONSIDER status
    WHEN Active THEN "running"
    WHEN Closed THEN "stopped"
    OTHERWISE "unknown"
```

What the check covers:

- Enumerations declared in the same file, records and BOOLEAN are checked, including inside `WHERE` and `LET` definitions.
- A NUMBER, a STRING or a DATE has no end of values, so a CONSIDER over one is complete only with an OTHERWISE, and the warning suggests it. A WHEN with a number or a piece of text, and an `EXACTLY` of one or of a value of an enumeration, matches that value, as in a [rule written as clauses](#multi-clause-decide-does-not-cover-all-cases). A CONSIDER written by hand reads numbers, pieces of text and `EXACTLY` exactly as the clauses do, so the two spellings of one rule warn alike. A keyed gap inside a pattern is suggested as a WHEN, with the key as the branches spell it, and a number repeated in another spelling is a redundant branch.
- The builtin container types MAYBE, EITHER and LIST are checked, constructors and contents alike: a CONSIDER over a `MAYBE` with no `WHEN NOTHING` branch is warned about, and so is one over a `LIST` with no `WHEN EMPTY`. `WHEN JUST Red` over a `MAYBE Colour` asks for `WHEN JUST Green` and `WHEN JUST Blue`. A number or a piece of text nested in a pattern (`WHEN JUST 1`, `WHEN "a" FOLLOWED BY rest`) is read the same way.
- A CONSIDER over an enumeration declared in an imported file gives no missing-case warning at all.
- Branches for every party, or for every action, of an EVENT leave out a `WAITUNTIL`, which nobody acted in. The warning then asks for ``WHEN EVENT `_` `_` `_` THEN``; an OTHERWISE does as well. This is found even for parties of a type declared in an imported file. It is not added to a list that says it shows only the first of more. See [EVENT](../regulative/EVENT.md#event-as-a-type).
- Past 64 missing branches to list, a CONSIDER with a number or a piece of text in a branch, written out or as the value of an `EXACTLY`, is told only what the branches without one leave open, as clauses are, and gets no warning when that list is too long as well.
  A CONSIDER with no such branch lists its first 128 missing branches instead, each a case that really is missing, where the check can read all its branches.
  The warning says when it lists only the first of more, and that adding them may not be enough: the check follows at most 128 cases still uncovered and gives up without a warning past that, which many added branches, or a CONSIDER of branches that each test several fields, can reach.
  It also says nothing where it cannot read a branch: an `EXACTLY` of anything but a number, a piece of text or a value of an enumeration stops the check for that match.
  A rule written as clauses is not given the longer list.
- Warnings never block evaluation: a file with warnings still runs its `#EVAL` directives.

A rule written as a list of clauses is checked the same way; its warning is [Multi-clause DECIDE does not cover all cases](#multi-clause-decide-does-not-cover-all-cases).

[CONSIDER](../control-flow/CONSIDER.md#missing-and-redundant-branches) gives the full rules, and [Exhaustiveness](../../concepts/type-system/exhaustiveness.md) explains why the check works this way.

---

<a id="lint-redundant-branch"></a>

### Redundant pattern match branch

**Warning:** `The following CONSIDER branch is redundant:`, followed by the branch

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

GIVEN c IS A Colour
GIVETH A STRING
label c MEANS
    CONSIDER c
    WHEN Red THEN "r"
    OTHERWISE "x"
    WHEN Blue THEN "b"
```

A branch can never be reached, because the branches above it, here the OTHERWISE, already cover every value it could match. A number repeated in another spelling (`WHEN 1.0` after `WHEN 1`) is also redundant.

**How to fix it:** Delete the branch, or move it above the more general one.

---

<a id="eval-non-exhaustive-patterns"></a>

### Non-exhaustive patterns at runtime

**Error:**

```
The value
  Withdrawn
reached a CONSIDER that has no branch for it.
Add a WHEN branch for this case, or a catch-all OTHERWISE branch.
If the CONSIDER has a warning, it lists the branches still needed.
```

**What went wrong:** Evaluation reached a CONSIDER whose branches do not cover the actual value of the scrutinee (shown in the message). Either the [warning](#non-exhaustive-pattern-match) was ignored, or the check could not see the gap: a missing value of an enumeration declared in another file gets no warning. A directive that stops this way makes `l4 run` exit with an error.
The last line of the message is quoted as the program prints it; for a CONSIDER with more than 128 missing branches the warning lists only the first 128, and says so.

When the event is a `WAITUNTIL`, which matches no branch that names a party or an action, the message says so; see [EVENT](../regulative/EVENT.md#event-as-a-type).

**How to fix it:** Add branches for the missing cases, or an OTHERWISE branch for everything else. A CONSIDER over a NUMBER, a STRING or a DATE always needs an OTHERWISE.

When the rule was written as a list of clauses rather than with a CONSIDER, the message talks about its clauses instead:

```
No clause of `label` matches these inputs.
The value that the last clause could not match is
  Suspended
Add a clause for this case, or end the clauses with one that matches every input.
```

Here `label` has a clause for `Active` and one for `Closed`, and was asked about `Suspended`. Add a clause for the missing case (the warning [Multi-clause DECIDE does not cover all cases](#multi-clause-decide-does-not-cover-all-cases) lists the clauses still needed), or end the list with a clause whose pattern matches anything. A rule with only one clause says "The only clause of `label` does not match these inputs." instead.

A value that nobody supplied never produces this message: a `CONSIDER` on it stops with [Needed the value of an assumed term](#needed-the-value-of-an-assumed-term) instead, `OTHERWISE` or not.

---

<a id="eval-missing-field"></a>

### A field the value does not have

**Error:**

```text
`delivery` has no field `amount`: only `payment` has.
Use a CONSIDER with a branch for `payment`, and say what the answer is for the others.
```

A value of an enumeration can have fields that the others do not. `l4 check` lets you read such a field of any of them, and reading it stops with this error when the value turns out to be another one.

**How to fix it:** Take the field in a CONSIDER, and give an answer for the rest:

```l4
DECLARE Action IS ONE OF
  delivery
  payment HAS amount IS A NUMBER

GIVEN action IS AN Action
GIVETH A NUMBER
`the amount paid` action MEANS
  CONSIDER action
  WHEN payment amount THEN amount
  OTHERWISE 0

#EVAL `the amount paid` delivery
```

---

## Regulative rules

### #EVAL shows the rule instead of an outcome

**Symptom:** `#EVAL` of a regulative rule prints the rule back (`PARTY Seller MUST ...`) instead of saying whether it was complied with.

A regulative rule is a `DEONTIC` value: it says what is owed, not what happened. To see an outcome, run it against events with `#TRACE`, giving a start time and what each party did and when:

```l4
DECLARE Party IS ONE OF Seller, Buyer
DECLARE Action IS ONE OF `deliver the goods`, `pay`

GIVETH A DEONTIC Party Action
`the delivery duty` MEANS
    PARTY Seller
    MUST `deliver the goods`
    WITHIN 14
    HENCE FULFILLED
    LEST BREACH

#TRACE `the delivery duty` AT 0 WITH
    PARTY Seller DOES `deliver the goods` AT 3
```

This gives `FULFILLED`. See [Regulative rules](../regulative/README.md) and [EVENT](../regulative/EVENT.md).

### A rule that starts itself again

**Warning:** one of

- `` `reminder` can start itself again: a HENCE or LEST in it leads back to `reminder`. I could not check that this comes to an end, because ... ``
- `` `pay at once` starts itself again with no time passing: ... ``
- `` `chaser` starts 2 copies of itself at once: its LEST joins them with RAND. ``
- ``@ends-because is above `late fee`, but I find no way for `late fee` to lead back to itself, so I see nothing for the mark to explain.``

A rule whose `HENCE` or `LEST` leads back to itself, directly or through other rules, has to come to an end when it is run over a list of events: each new copy of the duty has to wait, for an event or for some time to pass.
The first three warnings say that L4 cannot see that it waits, that it can see it does not, or that it can see the number of copies open grows each time round.
The fourth says that an `@ends-because`, the mark that answers the first warning, is above a rule L4 finds no way back to itself from, so L4 sees nothing for it to explain.

**How to fix it:** see [Rules that start themselves again](../regulative/rules-that-start-themselves-again.md), which takes each warning in turn, says when `@ends-because` is the answer, and says when it is not.

<a id="lint-lest-without-deadline"></a>

### A LEST that can never be reached

**Warning:** `This LEST can never be reached, because the rule has no deadline.`

```l4
DECLARE Party IS ONE OF Tenant, Landlord
DECLARE Action IS ONE OF payRent, refund

GIVETH A DEONTIC Party Action
`the rent` MEANS
    PARTY Tenant
    MUST  payRent
    LEST  PARTY Landlord MUST refund WITHIN 10
```

After `MUST`, `DO` or `MAY`, the `LEST` is what follows when the deadline passes without the action.
This rule has no `WITHIN` and no `BEFORE`, so it has no deadline: it waits for the rent however long it takes, and time alone never takes it to its `LEST`.
A `#TRACE` that waits a million time units still ends with the rent owed and no refund.
A forgotten `WITHIN` is the usual cause.

An `AFTER` with no `WITHIN` draws the warning too: it says when the action may begin, not when it is due.
Under `EVERY`, a `WITHIN` on the `ONCE` or `UPON EACH` line is a deadline, so a rule with one there is not warned about.
A `MUST NOT` (or `SHANT`) is never warned about: its `LEST` follows the forbidden act, deadline or not.

**How to fix it:** add a `WITHIN` (or a `BEFORE`) to say by when the action is due, or, for a `MAY`, when the permission ends.
If nothing should follow, remove the `LEST`.
See [Deadlines and consequences](../regulative/consequences.md#hence-and-lest) for when a `LEST` is taken.

---

<a id="lint-ending-drops-a-duty"></a>

<a id="lint-ending-drops-an-instalment"></a>

<a id="lint-ending-drops-what-follows"></a>

### Something that an ending drops

**Warning:** `If this contract is ended after PARTY Seller DOES deliver and before this is done, it is dropped:`, and the duty.

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF deliver, pay, terminate, `return the deposit`

GIVETH A DEONTIC Party Action
`the sale` MEANS
  UNTIL PARTY Buyer DOES terminate
    PARTY Seller MUST deliver WITHIN 10
      HENCE PARTY Buyer MUST pay WITHIN 30
```

When the buyer terminates after the delivery, the price is dropped with the rest of the part: it is there because the seller performed, and an ending keeps only what an earlier failure left owing.
The warning prints the clause to write beside the part, so that the price outlasts it:

```l4
  (UNTIL PARTY Buyer DOES terminate
     PARTY Seller MUST deliver WITHIN 10)
  RAND PARTY Seller MAY deliver WITHIN 10 HENCE (PARTY Buyer MUST pay WITHIN 30)
```

The clause is a `MAY`, and not the `MUST` of the duty it waits for.
The duty itself stays in the part, as the example shows.
A `MUST` beside the part would still be owed when the part has ended, and breached when its time was over, so that the buyer's terminating before delivery would be a breach of the seller's duty.
The warning says so under the clause.

An ending before the duty is done drops the duty, with the clause as without it, as long as the duty is not then done afterwards.
The clause is not ended with the part, so a duty done after the end, inside the clause's own time, makes the price owed: the buyer ends the contract on day 3, the seller delivers on day 5, and the price is owed and breached.

Where the duty it waits for is a side of an `ROR` in the part, the warning adds that the clause is not a side of it: when the other side of the `ROR` is done as well, the `ROR` is fulfilled and the duty the warning shows goes with it, but beside the part that duty is owed after the performance, whatever the other side does.
The warning says this only where the duty it waits for starts a side of the `ROR`; where that duty is deeper in a side, in a `HENCE`, the clause differs in the same way and the warning does not say so.

Under the clause the warning says what it does not do by itself:

- that a name in it means nothing outside the rule it was taken from. Make the clause a rule of its own, with that name as an input;
- that it is for one performance, where the act can be done again. Start it again after its `HENCE`;
- that it has no time limit, so that it still waits when the part has ended. Give it a `WITHIN`.

Two more warnings say the same of other things that an ending drops, and print what to write instead:

- `This is part of what follows from a failure.` A payment that comes after another in its `HENCE` is dropped when the first is made, because what follows from a failure is kept only until the party who failed has done what is asked. Write the two side by side after the `LEST`. Both times then count from the failure.
- `This follows an ending that is itself in a part that can be ended.` What follows the inner ending goes when the outer one comes. Where one clause can wait for the same ending beside the outer part, the warning prints it.

If the duty is meant to go, as rent for the months after a lease has ended does, nothing needs to be done.
See [UNTIL and EXPIRES](../regulative/UNTIL.md#what-is-kept-and-what-is-dropped).

---

<a id="lint-ending-keeps-the-next-round"></a>

### A next round that an ending does not stop

**Warning:** `If this contract is ended (the ending on line 12), the round that this LEST leads back to can still be owed after the end, as if for the failure.`

```l4
DECLARE Party IS ONE OF Tenant, Landlord
DECLARE Action IS ONE OF `pay the fee`, `pay the fee late`, `end the lease`

GIVETH A DEONTIC Party Action
`the fees` MEANS
  PARTY Tenant MUST `pay the fee` WITHIN 30
    HENCE `the fees`
    LEST  (PARTY Tenant MUST `pay the fee late` WITHIN 10) RAND `the fees`

GIVETH A DEONTIC Party Action
`the lease` MEANS
  UNTIL PARTY Landlord DOES `end the lease`
    `the fees`
```

An ending keeps what a `LEST` led to, so that damages are still owed after the contract is ended.
Here the `LEST` also starts the next round, so when a fee is missed, the next round is owed for that failure, and `end the lease` does not stop it.
A later round is kept only if the one before it is missed too.

**How to fix it:** start the next round in the `HENCE` of the late payment, and not in the `LEST`.

```l4
DECLARE Party IS ONE OF Tenant, Landlord
DECLARE Action IS ONE OF `pay the fee`, `pay the fee late`, `end the lease`

GIVETH A DEONTIC Party Action
`the fees` MEANS
  PARTY Tenant MUST `pay the fee` WITHIN 30
    HENCE `the fees`
    LEST  PARTY Tenant MUST `pay the fee late` WITHIN 10
            HENCE `the fees`

GIVETH A DEONTIC Party Action
`the lease` MEANS
  UNTIL PARTY Landlord DOES `end the lease`
    `the fees`
```

The late payment is still owed after the lease is ended, and the rounds that follow it are not.
Only the `HENCE` of a duty of the party who failed does that: what follows somebody else's performance is still kept.
Parties are compared as they are written, so a party that is a name other than one of the declared parties, such as a rule's input, is taken to be the one in breach, and nothing is said.
See [What is kept, and what is dropped](../regulative/UNTIL.md#what-is-kept-and-what-is-dropped).

---

<a id="lint-time-on-an-ending-line"></a>

### A time on an ending line

**Note:** `WITHIN 10 here says until when this act can end the part. The part does not end when that time is over.`

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF deliver, pay, terminate, `return the deposit`

GIVETH A DEONTIC Party Action
`the sale` MEANS
  UNTIL PARTY Buyer DOES terminate WITHIN 10
    PARTY Seller MUST deliver WITHIN 60
```

The buyer can end this sale for ten days, and after that it can no longer be ended.
If that is what you mean, leave it.
If the sale is to end after ten days, write `EXPIRES AFTER 10` as the heading.

---

<a id="lint-ending-act-is-forbidden"></a>

### A ban on the act that ends the part

**Warning:** `The act that ends this part is one that this ban in it forbids`

```l4
DECLARE Party IS ONE OF Borrower, Lender
DECLARE Action IS ONE OF repay, sell

GIVETH A DEONTIC Party Action
`the loan` MEANS
  UNTIL PARTY Borrower DOES sell
    PARTY Borrower SHANT sell
```

The act that ends a part is not seen by anything in it, so selling ends this ban and does not break it.

**How to fix it:** write the ban beside the part, or give the ending line an act or a condition that is not what the ban forbids.

---

<a id="lint-ending-names-no-act"></a>

### An ending line that names no act

**Warning:** `` `termnate` is not the name of an act, so it is a new name, and any act by PARTY Buyer ends the part. ``

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF deliver, pay, terminate, `return the deposit`

GIVETH A DEONTIC Party Action
`the sale` MEANS
  UNTIL PARTY Buyer DOES termnate
    PARTY Seller MUST deliver WITHIN 60
```

A name in an action that is not in scope is a new name, which matches whatever is done (see [What a name in an action means](../regulative/consequences.md)).
So the buyer's first act of any kind would end this sale.

**How to fix it:** correct the spelling.
If any act by that party is to end the part, say so with `PROVIDED TRUE`, and the warning goes.

---

<a id="check-last-day-not-a-day"></a>

### A last day that is not a day

**Error:** `EXPIRES ON takes a day: a DATE, or a NUMBER where the contract counts days.`

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF deliver, pay, terminate, `return the deposit`

GIVETH A DEONTIC Party Action
`the sale` MEANS
  EXPIRES ON "31 December"
    PARTY Seller MUST deliver WITHIN 60
```

**How to fix it:** write the day as a DATE, `EXPIRES ON (YMD 2026 12 31)`, or as a NUMBER.
`EXPIRES AFTER` takes a length of time instead: a NUMBER of days, or a [period](../regulative/periods.md).

---

<a id="lint-duty-after-the-last-day"></a>

### A duty due after the last day

**Warning:** `This side of an ROR is due after the last day of the term: WITHIN 15, against EXPIRES ON 10 (line 6):`, and `This duty is due after the last day of the term` for any other duty: one on its own, one of several joined with `RAND`, one branch of an `IF`, one arm of a `CONSIDER`, one in a rule with a `WHERE` or a `LET`, or one of several in a side of an `ROR`.

```l4
DECLARE Party IS ONE OF Tenant, Landlord
DECLARE Action IS ONE OF `return the keys`, `pay by next month`

GIVETH A DEONTIC Party Action
`the lease` MEANS
  EXPIRES ON 10
    (PARTY Tenant MUST `return the keys` WITHIN 8) ROR (PARTY Tenant MUST `pay by next month` WITHIN 15)
```

A last day belongs to a term, the part under `EXPIRES`.
When the last day is over the term ends, and a duty that is still pending is dropped.
The run says so in a note.
Here the payment is due on the 15th, and the term ends on the 10th, so the payment is dropped before it falls due.

Most terms are written with `RAND`, and a member of a `RAND` starts with the term as a duty on its own does.
Only the late member is named, and in the words for a duty on its own:

```l4
DECLARE Party IS ONE OF Tenant, Landlord
DECLARE Action IS ONE OF `return the keys`, `pay by next month`

GIVETH A DEONTIC Party Action
`the lease with two duties` MEANS
  EXPIRES ON 10
    (PARTY Tenant MUST `return the keys` WITHIN 8) RAND (PARTY Tenant MUST `pay by next month` WITHIN 15)
```

This is a warning and not an error: `l4 check` succeeds, and `l4 run` runs the file as it did before.
L4 cannot tell which of the ways out below was meant.

**How to fix it:** if the duty is meant to be done inside the term, give it a time inside the term, here `WITHIN 10` or less.

If it is meant to survive the term, take it out and write it after the term, in its `HENCE`, or beside the term, joined with `RAND`:

```l4
DECLARE Party IS ONE OF Tenant, Landlord
DECLARE Action IS ONE OF `return the keys`, `pay by next month`

GIVETH A DEONTIC Party Action
`the lease` MEANS
  EXPIRES ON 10
    PARTY Tenant MUST `return the keys` WITHIN 8
  HENCE PARTY Tenant MUST `pay by next month` WITHIN 30
```

If it is meant to go with the term, nothing needs to be done.

**When it is said:** where the last day (`EXPIRES ON n` or `EXPIRES AFTER n`) and the time of the duty can be compared when the file is checked, and the duty starts with the term.
A number can be compared when it is written out, or when it is the name of a rule in the same file that has no inputs and is a plain number, as in `` `rent days` MEANS 15 ``; a name imported from another file, or a body that is itself a `WHERE` or `LET` that works out a number, is not followed.
The warning shows a time as the author wrote it, `WITHIN` `` `rent days` ``.
The duties that start with the term are the ones directly in it: a duty on its own, each member of a `RAND`, each side of an `ROR`, each branch of an `IF`, each arm of a `CONSIDER`, the body of a `WHERE` or a `LET`, the rule that a name calls (also when its inputs are given by name), what follows a `RECORD` with a `HENCE`, to any depth, and a duty of `EVERY` that has no `ONCE` or `UPON EACH` line.
A duty in a rule with a `WHERE` or a `LET` is read as it is without them:

```l4
DECLARE Party IS ONE OF Tenant, Landlord
DECLARE Action IS ONE OF `pay by next month`

GIVETH A DEONTIC Party Action
`the rent` MEANS
  PARTY who MUST `pay by next month` WITHIN 15
  WHERE who MEANS Tenant

GIVETH A DEONTIC Party Action
`the lease with a where` MEANS
  EXPIRES ON 10
    `the rent`
```

A side of an `ROR` that is one duty is named as `This side of an ROR`, and so is one that is a rule with a `WHERE` or a `LET` over one duty.
A side that is several duties is read duty by duty, and each is named as `This duty`.
The time of the duty is `WITHIN b`, or `AFTER a WITHIN b`, which is due `a + b` days from the start of the term: `AFTER 6 WITHIN 5` against `EXPIRES ON 10` is due on the 11th, and is warned of.
A duty inside a part that is itself inside the term, such as an `UNTIL` under an `EXPIRES`, starts with the term as well, and is read.
When more than one last day reaches a duty, the warning names the earliest.
A duty that two terms reach through one rule is named once, with the earlier last day.

It is silent:

- where a notice sets the last day, as in `EXPIRES ON end WHEN …`, or where the last day or the time of the duty is not a plain number (a sum such as `10 + 5`, a name that takes an input, a calendar date), or the time is counted from an anchor;
- for an `AFTER` with no `WITHIN`, which opens a window and sets no time to do the duty;
- where the duty starts after the term starts: it follows a `HENCE`, or stands in a `LEST`, however many duties are joined there;
- for a `RAND` beside the term, joined to it and not inside it;
- for a duty of `EVERY` that has a `ONCE` or `UPON EACH` line;
- for a duty that is handed to a rule as an input, as in `` `pass it on` (PARTY Tenant MUST … WITHIN 15) ``: it starts where the rule uses it, which is not followed;
- for a duty written as a lambda inside a `LET`, which starts where the lambda is applied, which is not followed;
- for a permission (`MAY`) and for a ban (`SHANT`), wherever they stand;
- for a duty due on the last day itself, which is inside the term.

An `EXPIRES ON` names a day of the file's clock, and a `WITHIN` counts from where its term starts.
The check reads both from the start of the trace.
So a term that starts later, in the `HENCE` of another duty for instance, can have a duty that falls due after its last day and still be left without a warning: with `EXPIRES ON 10` in the `HENCE` of a duty that is done on day 7, a duty `WITHIN 5` is due on day 12.
The warning is never said wrongly for that reason, only left unsaid.
An `EXPIRES AFTER` counts from the start of its term as a `WITHIN` does, so there the two are compared exactly.

See [UNTIL and EXPIRES](../regulative/UNTIL.md).

---

<a id="lint-ban-ends-with-the-term"></a>

### A ban that ends with its part

**Note:** `This ban ends when the term it is in ends (the ending on line 6):`

```l4
DECLARE Party IS ONE OF Discloser, Recipient
DECLARE Action IS ONE OF `share a secret`, `tell an outsider`

GIVETH A DEONTIC Party Action
`the nondisclosure agreement` MEANS
  EXPIRES AFTER 365
    (PARTY Discloser MAY `share a secret`) RAND (PARTY Recipient SHANT `tell an outsider`)
```

A ban ends with the part it is in, when an `EXPIRES` or an `UNTIL` ends that part.
A ban on subletting should end with the lease, and a duty of secrecy should not.
L4 cannot tell which this is, so it says so of each ban in such a part, once, with the ban as the printer writes it: `SHANT` shows as `MUST NOT`, and a `PROVIDED` condition and the ban's own `WITHIN` are kept.
It is information and not a warning: `l4 check` succeeds, and `l4 run` runs the file as it did before.

**How to fix it:** if the ban is meant to end with the part, nothing needs to be done.
If it is meant to outlive the part, write it again after the part, in its `HENCE`, or beside the part, joined with `RAND`:

```l4
DECLARE Party IS ONE OF Discloser, Recipient
DECLARE Action IS ONE OF `share a secret`, `tell an outsider`

GIVETH A DEONTIC Party Action
`the nondisclosure agreement` MEANS
  EXPIRES AFTER 365
    (PARTY Discloser MAY `share a secret`) RAND (PARTY Recipient SHANT `tell an outsider`)
  HENCE PARTY Recipient SHANT `tell an outsider`
```

**When it is silent:**

- for the shorthand `SHANT … UNTIL`, which is there to end a ban;
- where the same party and the same act stand again in the `HENCE` of the ending, or beside the part, joined with `RAND`; a neighbour joined with `RAND` that has an ending of its own does not count, because what is in its part ends with it, and only what follows its ending stands beside this one;
- for a ban whose own `WITHIN` is a plain number that is not after a fixed last day, because the ban is over by then;
- for a permission, which is not named, and for a ban of `EVERY`, which is not read;
- for a ban in the `LEST` of a duty in the part, which is not read, and for a ban written after the ending, in its `HENCE`, which is not in the part.

See [UNTIL and EXPIRES](../regulative/UNTIL.md).

---

<a id="lint-exit-by-ror"></a>

### A contract that is left by an ROR

**Warning:** `This permission is one side of an ROR, so using it counts as performing the contract, and a breach before it is forgotten, unless the same act also ends this part of the contract`, or, for a permission that has a time, `This permission is one side of an ROR, and it has a time.`

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF deliver, pay, terminate, `return the deposit`

GIVETH A DEONTIC Party Action
`the sale` MEANS
  (PARTY Seller MUST deliver WITHIN 10) ROR PARTY Buyer MAY terminate
```

An `ROR` is fulfilled as soon as one side is, so when the buyer terminates, the seller's late delivery is no longer a breach, and no damages are owed for it.
That is not so where the same act also ends the part, as under `UNTIL PARTY Buyer DOES terminate` over this `ROR`.
There the part ends when the buyer terminates, and if the delivery was missed by then and its `LEST` is still owed, that `LEST` stays owed, and missing it is a breach.

**How to fix it:** if the permission is meant to end the contract, write it as a heading over the other side: `UNTIL PARTY Buyer DOES terminate`.
See [UNTIL and EXPIRES](../regulative/UNTIL.md).

#### A permission with a time

A permission that has a `WITHIN` or a `BEFORE`, with no `HENCE` or `LEST` of its own, does more than count as performing when it is used.
If nobody uses it by then, it lapses, and a permission that lapses is fulfilled.
An `ROR` is fulfilled as soon as one side is, so the lapse fulfils the whole `ROR`, and the duty on the other side goes with it, even a duty that falls due before the permission's time is over:

```l4
DECLARE Party IS ONE OF Landlord, Tenant
DECLARE Action IS ONE OF terminate, repair

GIVETH A DEONTIC Party Action
`the lease` MEANS
  (PARTY Landlord MAY terminate WITHIN 20) ROR (PARTY Landlord MUST repair WITHIN 60)
```

With nobody acting, this is `FULFILLED`: on day 20 the permission lapses unused, and the repair that was due on day 60 is never owed.
The same holds with `BEFORE`, and with `AFTER 5 WITHIN 20`.
A permission with a time and no `LEST` of its own that is another side of the `ROR` has this effect too, so each of them is to be written in one of the ways below; where the warning prints only the heading, in that way.

The warning says this only for a lapse that comes first, "and nothing ends this part of the contract first".
An `EXPIRES` or an `UNTIL` over the `ROR` can end it before the permission lapses, also from a place where the check does not see it, such as another file.
Then, if a duty was missed by that time and its `LEST` is still owed, that `LEST` stays owed, and missing it is a breach.

**First ask of the text: if nobody does anything, is somebody in breach?**
If not, and using either side settles the whole clause at once, as in "must take the replacement sailing, or may collect the fare back", the `ROR` says what is meant, and the warning can be left.
If the permission is a second way to do the same job, as in "must repair the machine, or may replace it", write `MUST` on both sides; the warning does not suggest this.
[When the Text Says Or](../../tutorials/obligations/when-the-text-says-or.md) has a recipe for each kind of clause.
Otherwise use one of the two ways below.

**How to fix it:** the ways differ in when the duty begins.

If the duty begins only when the permission has lapsed (the landlord may terminate within 20 days, and otherwise must repair within 60), write the duty as the `LEST` of the permission, and count its time from the start with `OF THE ARMING`:

```l4
GIVETH A DEONTIC Party Action
`the lease` MEANS
  PARTY Landlord MAY terminate WITHIN 20 HENCE FULFILLED
    LEST PARTY Landlord MUST repair WITHIN 60 OF THE ARMING
```

With nobody acting, the repair is breached on day 60.
Terminating by day 20 gives `FULFILLED`.
A repair done after day 20 and by day 60 is taken, and one done before day 20 is not: the duty has not begun, so it is breached on day 60.
The warning offers this form only where the other side is one duty with `WITHIN` and a plain number of days, and nothing else: no `AFTER`, no `BEFORE`, no `HENCE`, no `LEST` of its own, and a time.
Where the permission's time is a plain number smaller than the duty's, it prints the form.
Where the permission's time is not a plain number, it says the form in words, and adds that the permission has to lapse before the duty's last day.
For any other duty it prints the heading below alone.

If the duty runs from the start, and using the permission ends it, so that doing the duty early counts, write the permission as a heading over the duty, with the same time, and the duty indented under it:

```l4
GIVETH A DEONTIC Party Action
`the lease` MEANS
  UNTIL PARTY Landlord DOES terminate WITHIN 20
    PARTY Landlord MUST repair WITHIN 60
```

With nobody acting, the repair is breached on day 60.
Terminating by day 20 ends the duty, and terminating after day 20 ends nothing.
A repair done at any time by day 60 is taken, before day 20 as well.
The duty goes indented under the heading: written at the same column, it does not parse (`parse/indentation`).
`l4 check` notes that a time on an ending line does not end the part by itself ([A time on an ending line](#lint-time-on-an-ending-line)); here the time is the time to do the act in, which is what is meant, and the note can be left.

For a duty that the `LEST` suits, where the permission lasts as long as the duty, or longer, the warning prints only the heading, and says why it does not offer the `LEST`: the permission lasts as long as the duty, or longer, so the duty would begin after its own last day.
Both times have to be plain numbers for this, with an `AFTER` on the permission counted into its time.
With the permission to day 80 and the repair due on day 60, a `LEST` written by hand begins the repair on day 80, with its day long past, so that nobody can perform it: nobody acting is a breach, and so is a repair on day 50, 80 or 85.
A termination in time, which uses the permission, is the only run that is not a breach.
The heading breaches on day 60 whatever is done after it, so that a termination on day 70 is too late, and a repair on day 50 is taken.
The file [exit-by-ror-with-a-date.l4](../../../jl4/examples/ok/exit-by-ror-with-a-date.l4) runs both forms, with `WITHIN` and with `BEFORE`.

#### A permission that leads on to something

A permission with something in its `HENCE` lapses in the same way, so a duty beside it in an `ROR` is lost in the same way when nobody acts:

```l4
DECLARE Party IS ONE OF Landlord, Tenant
DECLARE Action IS ONE OF `end the lease`, repair, `move out`

GIVETH A DEONTIC Party Action
`the lease` MEANS
      (PARTY Landlord MUST repair WITHIN 60)
  ROR (PARTY Landlord MAY `end the lease` WITHIN 20
         HENCE PARTY Tenant MUST `move out` WITHIN 30)
```

**Warning:** `This permission is one side of an ROR. If nobody does anything, and nothing ends this part of the contract first, the ROR is fulfilled by the end of the permission's time, and the duty on the other side (line 6) falls away, even if it was missed by then`

If the permission has no time, the `ROR` is not fulfilled but stays open, and the warning says instead that the `ROR` is never broken, even when that duty is missed.

If doing nothing is meant to be enough, as in "must take the next sailing, or may ask for the fare back", the `ROR` says what is meant, and the warning can be left.
L4 cannot tell the two apart: both are a duty beside a permission that leads to somebody else's duty.

**How to fix it:** write the permission as a heading over the duty, with its `HENCE` after it and the duty indented under both:

```l4
GIVETH A DEONTIC Party Action
`the lease` MEANS
  UNTIL PARTY Landlord DOES `end the lease` WITHIN 20
    HENCE PARTY Tenant MUST `move out` WITHIN 30
      PARTY Landlord MUST repair WITHIN 60
```

With nobody acting, the repair is breached on day 60.
If the landlord ends the lease by day 20, the repair is no longer owed, and the tenant must move out.
A `LEST` on the repair does not help: the permission still lapses, and that fulfils the `ROR`.

With more than two sides, put all the others under the heading, with `ROR` between them.
Each of them can still fulfil the `ROR` by itself, as a ban that is kept does.

It is said only where another side starts with a duty.
A choice of permissions, each with something in its `HENCE`, has nothing in it that is owed when nobody acts.

#### Where nothing is said

Nothing is said of these, which lapse in the same way and give `FULFILLED` when nobody acts:

- a permission with a `LEST` of its own: a `LEST FULFILLED` fulfils the `ROR` all the same, but a `LEST` that is a duty starts that duty at the lapse, so that nobody acting is a breach;
- a permission called by name, in an `EVERY`, under an `IF`, in a `RAND` with another permission, or under its own `UNTIL`;
- a duty that exists only in the `LEST` of the other side;
- an undated permission under an `EXPIRES` with nothing in its `HENCE`, which lapses with the term: the notice speaks of it only in its older words, which do not say so.

Nor is anything said of an `ROR` under an `EXPIRES` where the permission has something in its `HENCE`.
The last day can come before the permission lapses, and then the answer depends on what was missed by that day: most such clauses are `FULFILLED`, but a missed duty whose `LEST` is still owed stays, and is a breach.

---

<a id="eval-too-many-open-obligations"></a>

### More obligations were open at once than the limit

**Error:** `I stopped evaluating: more than 10000 obligations were open at once.`, then `The last one was armed in`, the name of the rule, and its place in your file; when that place is in a file yours imports, the message gives the place alone (`the definition at`). In `l4 batch` the place is in the copy of your file that L4 lays out for each row (`myfile.l4.batch2.l4`), so its line numbers are not your file's.

```l4
DECLARE Person IS ONE OF Alice, Carol
DECLARE Action IS ONE OF deliver, smoke

w1 MEANS PARTY Carol MUST deliver WITHIN 2 LEST (w3 ROR w1)
w3 MEANS PARTY Alice MAY smoke WITHIN 2 LEST (w1 RAND w3)

#TRACE w1 AT 0 WITH
  (WAITUNTIL 60)
```

Each time `w1`'s window closes, its `LEST` starts two obligations, `w3` and a new `w1`, and each of those does the same when its own window closes. What is open doubles every two units of time, so by time 60 it would be in the hundreds of millions. L4 counts the obligations a `#TRACE` or `#EVAL` has started and still holds, including any left waiting when the trace ends, and stops at 10,000. An obligation stops counting once it is handed on to its `HENCE` or `LEST`, once it is broken with no `LEST` to go to, or once the `RAND` or `ROR` it belongs to is decided without it, as when the other side of an `RAND` is broken or the other side of an `ROR` is kept. L4 does not decide an `RAND` or `ROR` while either side is still meeting events, so a side that can no longer matter may count until the trace ends.

A rule that starts itself again in its `HENCE` or `LEST`, as monthly rent does, holds one obligation open at a time, however long its trace, and never comes near the limit. Only the line that went over the limit stops: the lines after it still run, and `l4 run` exits with an error. In `l4 batch` that row fails, as a row with any other error does. Every `l4` command that works out values counts, and so do the REPL and the editor; the commands and the REPL take `--max-open N` to set the limit to N, and `--max-open none` to remove it. `l4 lts` stops at the same number, and `--max-obligations` changes it too.

**How to fix it:** Make sure that the `HENCE` or `LEST` of a rule that leads back to itself names one obligation, not two. If the rule really does mean that obligations multiply, give the trace fewer steps.

---

<a id="eval-too-many-joined-failures"></a>

### More failures were joined into one breach than the limit

**Error:** `I stopped evaluating: a RAND, an ROR or an EVERY would have joined more than 10000 failures into one breach.`, then `The join was in`, the name of the rule, and its place in your file; when that place is in a file yours imports, the message gives the place alone (`the definition at`).

```l4
DECLARE Actor IS ONE OF P, Q
DECLARE Action IS ONE OF x, y

GIVEN n IS A NUMBER
GIVETH A DEONTIC Actor Action
late n MEANS
    IF n EQUALS 0
    THEN BREACH BY P BECAUSE "late"
    ELSE half RAND half
    WHERE half MEANS late (n - 1)

#TRACE late 14 AT 0 WITH
  (WAITUNTIL 5)
```

A breach names every failure that caused it, and a breach of a `RAND`, or of an `ROR` whose sides' failures took effect at the same instant, names the failures of both sides (see [RAND and ROR](../regulative/consequences.md#rand-and-ror) for an `ROR` side that failed earlier, which is not named). Here each `late n` joins `late (n - 1)` with itself, so the list of failures doubles at each level, to 16,384 at `late 14`, every one of them the same failure, and no obligation is ever open. L4 bounds the list one `RAND`, `ROR` or `EVERY` may gather with the same number that bounds the obligations open at once, 10,000, and stops at the join that would go past it.

Only the line that went over the limit stops: the lines after it still run, and `l4 run` exits with an error. In `l4 batch` that row fails, as a row with any other error does. `--max-open N` sets this limit and the one on obligations open at once together, and `--max-open none` removes both.

**How to fix it:** Joining a breach with itself repeats its failures, so join different obligations instead. If the list really is meant to be that long, raise the limit with `--max-open`.

---

<a id="eval-waituntil-part-used"></a>

### The party or action of a WAITUNTIL

**Error:**

```text
The event is a WAITUNTIL: nobody acted in it, so it has no action to use as an operand of PLUS. Only a comparison with EQUALS, or a pattern, can read the action of a WAITUNTIL, and it is equal to no action of yours.
```

A rule that reads events was given a `WAITUNTIL`, and used its party or action as if somebody had acted.

**How to fix it:** Use the party or action only where a test that it EQUALS one of yours has come out TRUE, which it never does for a `WAITUNTIL`. [EVENT](../regulative/EVENT.md#event-as-a-type) says what a rule can do with one.

---

<a id="eval-too-many-obligations"></a>

### Too many obligations

**Error:** `More than 10000 obligations would be in force at once, so this stops here.`

A `HENCE` or `LEST` leads back to two obligations, and each of those does the same. Every round doubles what is owed:

```l4
`to deliver` MEANS PARTY Carol MUST deliver WITHIN 2 LEST (`may smoke` ROR `to deliver`)
`may smoke` MEANS PARTY Alice MAY smoke WITHIN 2 LEST (`to deliver` RAND `may smoke`)
```

**How to fix it:** Let each rule restart only itself, or end the chain with `BREACH` or `FULFILLED`. If the contract is meant to have this many, allow more: `l4 run contract.l4 --max-obligations 20000`. (`l4 lts` takes the same option, but says [More obligations were open at once than the limit](#eval-too-many-open-obligations) when it stops.)

---

<a id="check-action-pattern-not-comparable"></a>

### A function named in an action

**Error:**

```text
This pins a value that cannot be compared.

  `rent with service charge` (defined at rent.l4:5:1-27)

is of type

  FUNCTION FROM NUMBER TO NUMBER

An action written with a value in it accepts only events carrying that
same value, which means comparing the two. Two functions cannot be
compared, so no event could ever match this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

**What you wrote**, in a file called `rent.l4`:

```l4
DECLARE Party IS ONE OF Tenant
DECLARE Action IS ONE OF `pay rent` HAS amount IS A NUMBER

GIVEN a IS A NUMBER
`rent with service charge` a MEANS a PLUS 10

GIVETH A DEONTIC Party Action
`lease` MEANS
  PARTY Tenant
  MUST `pay rent` `rent with service charge`
  WITHIN 10
```

**What went wrong:** A name written as an input of an action refers to what it names when it names something in scope (see [Action patterns: reference or wildcard](../regulative/consequences.md#action-patterns-reference-or-wildcard)).
Here that is a function: it counts whether its type is written as a function type, is a name for one (`DECLARE Pricer IS A FUNCTION FROM NUMBER TO NUMBER`), or comes from a lambda defined above the rule.
An event matches the action only when its input equals what the name refers to, and two functions cannot be compared, so no event could match.
This error is the only one given for the mistake: the slot expects a `NUMBER`, but that is not reported as a second error, and neither is the note that the name refers to something.
A function that has no place in the source, such as an input that only the rule's `GIVEN` declares, is shown without one.

**How to fix it:** To compare with what the function gives, apply it in brackets: ``MUST `pay rent` (`rent with service charge` 100)``.
If a name that matches any amount was meant, give it a name that nothing else in scope uses.

**A field placeholder spelled like a function.** The same error is given when a field of a record, written as a placeholder in an action, has the spelling of a function in scope, whether the file defines the function or imports it.
The field is a placeholder where it is written, so the name's only other meaning is the function.
A field spelled like a value, a constant of the file or an input of the rule, refers to that value instead.
With `IMPORT prelude`, ``MUST `pay invoice` sum`` for a field `sum` is such a case.
When more than one function has the name, as the prelude's two `max` do, the error names each one with its type, and is given once:

```text
This pins a value that cannot be compared.

  max

names each of these functions, and no function can be compared:

  max (defined at prelude.l4:408:1-4) of type FUNCTION FROM MAYBE OF NUMBER AND MAYBE OF NUMBER TO MAYBE OF NUMBER
  max (defined at prelude.l4:305:1-4) of type FUNCTION FROM NUMBER AND NUMBER TO NUMBER

An action written with a value in it accepts only events carrying that
same value, which means comparing the two. Two functions cannot be
compared, so no event could ever match this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

Give the placeholder a name that nothing else in scope uses.
[Action patterns: reference or wildcard](../regulative/consequences.md#action-patterns-reference-or-wildcard) says how a name in an action is read.
The positions are those of the prelude's own source, and change when it does.

`l4 check` reports the refusal at the name.
A use of the name in the rule's `PROVIDED` is the placeholder where it is compared, as in `sum > 0`, and the function where it is applied, as in `sum (LIST 1, 2) > 0`, and neither draws an error of its own.
A use that fits both, such as an argument of a function that takes a value of any type, draws [Several definitions with the same name](#several-definitions-with-the-same-name).
The exception is a field whose type is a type parameter of the action's type that no earlier argument of the action has settled, and that nothing outside the action settles either: the rule's `GIVETH` names an action type that holds a function or a type variable of the rule, or the rule has no `GIVETH` and is not under the `HENCE` or `LEST` of a rule whose action has settled the parameter, nor in a later branch of a `CONSIDER` whose earlier branch has (the type that rule or branch settled is the one this rule is checked against, and the refusal is then the only error): there the name still means the function as well as the placeholder, and a comparison also draws [Several definitions with the same name](#several-definitions-with-the-same-name) for the operator, which is shown by its internal name, such as `__GT__`.
If the use means the placeholder, give it a spelling that nothing else in scope uses, as the error says, and write it that way wherever the rule means the placeholder: the refusal and those errors go.

**A value that holds a function.** A value whose type has a function among the arguments of a type application, a `LIST OF` functions or a `MAYBE` one, cannot be compared either, since comparing two lists compares their elements.
The error is given once, and says that the type holds a function:

```text
This pins a value that cannot be compared.

  `the steps` (defined at steps.l4:7:1-12)

is of type

  LIST OF (FUNCTION FROM NUMBER TO NUMBER)

which holds a function. An action written with a value in it accepts only
events carrying that same value, which means comparing the two, and a
function cannot be compared, so no event could ever match this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

**A name with no signature, defined below the rule.** A name with no signature that is defined lower in the file than the rule, a lambda or a constant, has no type when the rule is checked.
When the slot it fills holds a function, the slot says what the value cannot be, and the error is given with a message about the slot:

```text
This pins a value that cannot be compared.

  bump (defined at later.l4:10:1-5)

is written where the action holds a value of type

  FUNCTION FROM NUMBER TO NUMBER

and a value of that type cannot be compared: it is, or holds, a function.
An action written with a value in it accepts only events carrying that
same value, which means comparing the two, so no event could ever match
this one.

Pin something that can be compared, or -- if you meant a name that stands
for anything here -- give it a spelling nothing else is using.
```

The slot is read in the same way for the head of a `FOLLOWED BY` pattern, which fills a slot of the list's element type, and for its tail, which fills the slot of the whole list.
It is read for a value whose type is only partly known: a list or a `MAYBE` made of such a name (`LIST listed`, `JUST wrapped`) is refused where the slot holds a function, and so is the input of a constructor, wherever the constructor's type variable stands in the field's type (`Box boxed`, for a `Box OF` a function whose field is a `LIST OF` that variable).
A value whose own type is fully known is judged by that type: a number written where the slot holds a function is a type mismatch, since a number can be compared.
For a name such as `price` it is [A name in an action that does not fit its slot](#a-name-in-an-action-that-does-not-fit-its-slot), and for an expression, or a value written with `EXACTLY`, it is [Input of the wrong type](#input-of-the-wrong-type).
A constant defined below the rule is not known: `MUST scale seven`, with `seven MEANS 7` below the rule, is refused with this message and not as a type mismatch, although a number can be compared.

When the slot holds a number, nothing says the name is a function until its definition is reached, which comes after the rule.
The rule then draws the note that the name refers to the lambda, and the mistake is reported where the lambda is defined, as a type mismatch there: "From looking at the context, I have inferred that the type of this definition must be `NUMBER` but is here of type `FUNCTION FROM NUMBER TO NUMBER`".
Which rule the mismatch lands on depends on the rules above it: a rule that has already used the lambda in a slot has given it a type.

**Limits.**
The field types of a record are not read: a pinned value of a record type with a function field checks, and the first `#TRACE` stops with "Trying to check equality on types that do not support it" (`eval/unsupported-equality`).
A parameterised action type that the rule's `GIVETH` instantiates at a function is not read against the slot either.
With `DECLARE Act OF a, b IS ONE OF hand HAS item IS AN a, who IS A b`, the actor in the last parameter, and `GIVETH A DEONTIC Actor (Act OF (FUNCTION FROM NUMBER TO NUMBER), Actor)`, the rule `MUST hand bump Buyer`, for a lambda `bump` defined below the rule, checks with only the note that `bump` refers to the lambda, and the first `#TRACE` stops with the same message.
So does a pinned input whose type is the rule's own type variable: with `GIVEN t IS A TYPE` and `x IS A t`, and `GIVETH A DEONTIC Actor (Act OF t, Actor)`, the rule `MUST hand x Buyer` checks with no diagnostic, and traced with a function for `x` it stops the same way.
A function defined above the rule is refused, as in any slot.
The workaround is to leave the input a placeholder, with a name that nothing else in scope uses: `MUST hand anything Buyer` checks and is fulfilled by the event `hand bump Buyer`.
Decided by Claude 2026-12-14, ruled by Meng 2026-12-14: a pinned value whose type is not yet fully known, or mentions a function only as a type argument, is refused by a slot that holds a function, though some such values would compare (`EXACTLY NOTHING` in a `MAYBE OF` a function slot, `EXACTLY (LIST)` in a `LIST OF` functions slot); the workaround is to write the constructor out without `EXACTLY`: `NOTHING`, `EMPTY`, or a constructor with its fields, such as `Tag "x"`.
When the value's own type is not yet known, the error is the one above, which says the value is written where the action holds a value of the slot's type, and not that the value is of a type that holds a function.
A value declared to be of type `Tag OF FUNCTION FROM NUMBER TO NUMBER`, for a `DECLARE Tag OF a HAS label IS A STRING` whose fields hold no function, is refused for the same reason.
Where the known part of the value's type does not fit the slot, as `EXACTLY NOTHING` does not fit the function slot of an action that holds a function and not a `MAYBE`, the error is [Input of the wrong type](#input-of-the-wrong-type).
The constructor written out without the keyword is a constructor pattern and is not read this way, and it matches the event that carries it: `NOTHING` in the `MAYBE OF` slot, `EMPTY` in the `LIST OF` slot, and `Tag "x"` in the `Tag OF` slot are not refused.
That is the workaround.
Giving the value a type that holds no function is not one: a value of such a type does not fit the slot, and is a type mismatch.

---

<a id="lint-action-pattern-reference"></a>

### A name in an action refers to something in scope

**Note** (severity Information):

```text
In this action, `standard deposit` refers to

  `standard deposit` (at lease.l4:4:1-19)

If you wanted a placeholder variable that matches any value, choose a name not already taken.
```

**What you wrote**, in a file called `lease.l4`:

```l4
DECLARE Firm IS ONE OF Acme
DECLARE Act IS ONE OF `pay deposit` HAS amount IS A NUMBER

`standard deposit` MEANS 500

GIVETH A DEONTIC Firm Act
`lease` MEANS
  PARTY Acme
  MUST `pay deposit` `standard deposit`
  WITHIN 10
```

**What it means:** The note is information, and by itself the file checks.
A name written as an input of an action refers to what it names when it names something in scope, so only a payment of 500 fulfils this rule.
The note says which definition the name refers to, and where it is, for a name that refers to a value defined at the top of the file or imported.
An input of a section `GIVEN` draws it as well, as a value at the top of the file does.
When the name has more than one meaning, the note names the one the rule uses, which is the one whose type fits.
It is not given for a name that is the action itself, for a rule input or another local value, or for an expression in brackets; a name alone in brackets draws it, as the name does without them.
It can stand beside an error about the same name that comes from comparing it with its slot, such as [A name in an action that does not fit its slot](#a-name-in-an-action-that-does-not-fit-its-slot).
It is not given beside an error about the name itself: a name that is ambiguous is [Several definitions with the same name](#several-definitions-with-the-same-name), and a name that refers to a function is [A function named in an action](#a-function-named-in-an-action).

**What to do:** Nothing, if the rule says what you meant.
If a placeholder that matches any amount was meant, give it a name that nothing else in scope uses.
[Action patterns: reference or wildcard](../regulative/consequences.md#action-patterns-reference-or-wildcard) says how a name in an action is read.

---

<a id="lint-deprecated-exactly"></a>

### EXACTLY is deprecated

**Warning:**

```text
EXACTLY is no longer needed here, and it is being retired.
Nothing is broken: the file still checks, runs and exports as before.

A name written in an action already refers to the thing it names, and a
parenthesised expression is already read as an expression. Write

  price

in place of the EXACTLY and this rule means exactly what it means now.
```

**What you wrote:**

```l4
DECLARE Party IS ONE OF Buyer
DECLARE Action IS ONE OF payment HAS amount IS A NUMBER

GIVEN price IS A NUMBER
GIVETH A DEONTIC Party Action
`pay the price` price MEANS
  PARTY Buyer
  MUST payment (EXACTLY price)
  WITHIN 10
```

**What it means:** `EXACTLY` before a name or an expression in an action says to compare an event's value with it.
A name in an action does that without the keyword, and so does an expression in brackets, so the warning says what to write instead.
It is given only for actions of a regulative rule; `EXACTLY` in a `CONSIDER` is not deprecated.
This form is given only when the action's pattern checks, each input and `FOLLOWED BY` element included, and the action type it is checked against.
Beside an ambiguous name, a function that cannot be compared, or a value that does not fit its slot, only the error is given, and so for every `EXACTLY` in the action's pattern, whichever element of a `FOLLOWED BY` pattern or whichever input the error is in.
An error in the action's `PROVIDED`, `WITHIN`, `HENCE` or `LEST` does not withhold it.
An `EXACTLY` inside an input that applies a function, `MUST pay (double (EXACTLY price))`, draws it too.

The warning has other forms, for the cases where dropping the keyword would change what the rule requires, or break it.
Their first lines are `EXACTLY is being retired, but here it cannot simply be dropped.`, followed by the reason.

| What follows `EXACTLY`                                            | What to write instead                                                                      |
| ----------------------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| A name that is not defined, such as a misspelling                 | Correct the name. Without the keyword it would match anything.                             |
| A name that is both a value and a constructor                     | Rename one of the two, then drop the keyword.                                              |
| A field of a record, `EXACTLY (total order)`                      | Write the field with `'s`: `(order's total)`.                                              |
| Any other expression, such as ``EXACTLY (Red `mixed with blue`)`` | Keep the keyword, or give the value a name in a `WHERE` and write that name in the action. |

The last two rows are for brackets that, without the keyword, are read as a pattern: one that starts with a constructor or with a name that names nothing, or that holds such a name as an input of a constructor, and one that starts with a name that refers to something and has an input written with `FOLLOWED BY`.
These forms are given whatever the check of the operand says: beside its error when the operand names nothing in scope (`check/unknown-identifier`), and alone when it names a constructor and a value, which check.

**How to fix it:** Write the name without `EXACTLY`: `MUST payment price`.
Write an expression in brackets without the keyword: `MUST payment (price PLUS 50)`.

---

## Export

### An @export input that is a rule, not a value

**Error:** `Function type inputs are not supported for @export.` — or, for the other
spelling, `The @export rule … reads …, which is assumed and takes 1 input of its own.`

**What you wrote:** A published rule that depends on a rule somebody else is expected to supply.

```l4
ASSUME Person IS A TYPE

GIVEN p IS A Person
ASSUME `is eligible` p IS A BOOLEAN

@export Whether the person may apply
GIVEN who IS A Person
GIVETH A BOOLEAN
DECIDE `may apply` IF `is eligible` who
```

**What went wrong:** `@export` publishes a rule as a web endpoint, and a request reaches it as
JavaScript Object Notation (**"JSON"**). JSON carries **values** — a number, a date, a yes or no, a
record of those. It cannot carry a rule. So an input that is itself a rule can never be supplied,
and every request would stop on it.

Three ways of writing the same mistake, all refused:

| what you wrote                                                      | how many inputs it takes |
| ------------------------------------------------------------------- | ------------------------ |
| `GIVEN p IS A Person` above ``ASSUME `is eligible` p IS A BOOLEAN`` | 1                        |
| ``ASSUME `is eligible` IS A FUNCTION FROM Person TO BOOLEAN``       | 1                        |
| ``GIVEN `is eligible` IS A FUNCTION FROM Person TO BOOLEAN``        | 1                        |

An assumed name that takes **no** inputs is a value, and stays publishable: `ASSUME age IS A NUMBER`
is exactly the sort of thing a request supplies. Its
[type has to be written](#an-export-that-reads-an-assume-with-no-type).

The check follows every rule the published one reaches, so moving the assumed rule behind a helper
does not silence it — that set is precisely what a request would have to fill in.

**How to fix it:** any of three moves, and the message names all three.

1. **Give the rule a definition** — `DECIDE` or `MEANS` — so nothing outside has to supply it.
2. **Take what it is asked about as an ordinary input.** If `` `is eligible` `` is really a fact
   about the person, make it a field of the person's record and let the request send that.
3. **Remove the `@export`.** The rule still checks, runs and compiles; it is simply not published.

Compiling to [Blawx](../../exports/blawx.md) is the one place this shape is fine as written, because
a Blawx interview asks a person for the answer instead of receiving it in a request. `l4 export blawx` will
still compile such a file even though `l4 check` refuses to publish it.

---

<a id="check-export-assume-untyped-input"></a>

### An @export that reads an ASSUME with no type

**Error:**

```
The @export rule `cost of` reads `rate`, which is assumed with no type written.
A request has to supply it, and nothing says what kind of value to send.
Write its type. ASSUME is being retired, so say it with a GIVEN indented under
the heading of the section whose rules read it (add a § heading if the file has none):

  § <heading>
      GIVEN rate IS A <type>

Until you move it, the type can go on the ASSUME itself:

  ASSUME rate IS A <type>
```

**What you wrote:**

```l4
ASSUME rate

@export What this amount comes to
GIVEN amount IS A NUMBER
GIVETH A NUMBER
`cost of` amount MEANS amount TIMES rate
```

**What went wrong:** `rate` has a name and nothing else.
A published rule that reads it needs its value in every request, and the endpoint cannot tell a caller what to send, because you have not said whether `rate` is a number, a date, a yes or no, or something else.
L4 can often work out a type from how a name is used, but it does not publish that guess for you.

The check follows every rule the published one reaches, including rules in imported files.
An `ASSUME` with no type that no published rule reads is not an error, and neither is a section `GIVEN` with no type.

**How to fix it:** Move the declaration to a section `GIVEN` with its type, which is the form the [deprecation warning](#assume-is-being-retired) on the same `ASSUME` recommends:

```l4
§ `Rates`
    GIVEN rate IS A NUMBER

@export What this amount comes to
GIVEN amount IS A NUMBER
GIVETH A NUMBER
`cost of` amount MEANS amount TIMES rate
```

Or, until you move it, write the type after `IS A` on the `ASSUME`: `ASSUME rate IS A NUMBER`.
A `GIVETH` line above the `ASSUME` also counts as a type, and stops this error.
Prefer one of the two above: `l4 batch` does not yet hand the value over to a name whose type is written only in a `GIVETH`, so the rule stops on it.

**When the `ASSUME` is in an imported file**, writing its type there stops the error but does not help, because a request cannot supply a name that an imported file assumes.
Give the name a definition in that file, or make it an input, with its type, of the published rule and of each rule on the way that reads it.
The message says which file:

```
The @export rule `cost of` reads `rate`, which is assumed with no type written in an imported file:

  rate (at rates.l4:1:8-12)

A request cannot supply a name that an imported file assumes, even one with a type.
Give it a definition there, or make it an input, with its type, of `cost of` and of each rule that reads it:

  GIVEN rate IS A <type>
```

An imported `ASSUME` that takes inputs of its own (``ASSUME `bump` x``) is a rule, and a rule cannot be an input, so for that one the message offers only a definition, or an ordinary input of the published rule:

```
`bump` takes inputs of its own, so it is a rule, and a request carries values, not rules.
Give it a definition there (DECIDE or MEANS), or take what it is asked about as an
ordinary input of `cost of`.
```

---

<a id="check-export-clauses-without-given"></a>

### An @export of clauses with no GIVEN

**Error:**

```
`size` is published with @export, but its inputs have no names: add a GIVEN that names and types each one.
```

**What you wrote:**

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

@export
DECIDE size Red   n IS n
DECIDE size Green n IS n + 1
DECIDE size Blue  n IS 0
```

**What went wrong:** `@export` publishes a rule as a web endpoint, and a request to it supplies each input by name, as a value of that input's type.
A rule written as clauses with patterns and no `GIVEN`, whether one clause or several, has neither.
L4 names its inputs itself, `input 1`, `input 2` and so on, and works out their types from the patterns and the clause bodies, so a request could not say which input a value is for, and there is no declared type to check the value against.
So an `@export` of such a rule is an error, reported at the `@export` line, because that is where the missing `GIVEN` goes.
The error stops the whole file from checking: `l4 run`, the REPL, `l4 batch` and every exporter refuse the file, the `#EVAL`s of its other rules included, and jl4-service will not deploy it, until you add the `GIVEN` or remove the `@export`.
`@export default` is refused the same way.
Without `@export`, clauses with no `GIVEN` are fine.

**How to fix it:** Add a `GIVEN` below `@export` that names and types each input, in the order the patterns appear, and say what the rule gives back with `GIVETH`:

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

@export
GIVEN c IS A Colour
      n IS A NUMBER
GIVETH A NUMBER
DECIDE size Red   n IS n
DECIDE size Green n IS n + 1
DECIDE size Blue  n IS 0
```

The rule is then published with the inputs `c` and `n`.
Or remove the `@export`, if the rule is not meant to be published.

---

<a id="check-export-event-type"></a>

<a id="check-export-function-input"></a>

<a id="check-export-function-result"></a>

<a id="check-export-deontic-type"></a>

<a id="check-export-unsupported-type"></a>

### An @export with an input or result that cannot be sent yet

**Warning:**

```
`who acted` cannot be deployed, because its input `e` is an EVENT.
Take the party, the action and the time as separate inputs, and build the event inside the rule.
```

The first line names the input, or says "its result", and says what the type is.
The second line says what to do about it, and is different for each kind of type.

**What you wrote:**

```l4
DECLARE Party IS ONE OF alice, bob
DECLARE Act IS ONE OF ping, pong

@export Who acted
GIVEN e IS AN EVENT Party Act
GIVETH A Party
`who acted` MEANS
  CONSIDER e
  WHEN EVENT p a n THEN p
```

**What went wrong:** `@export` publishes a rule as a web endpoint, and a request to it supplies each input as a value written in JSON, and the answer comes back as a value written in JSON.
That works for a `NUMBER`, a `BOOLEAN`, a `STRING`, a `DATE`, a `TIME`, a `DATETIME`, a `LIST OF` or a `MAYBE` of those, and a type that you declare as a record or as an enumeration of those.
It does not work yet for these, so an `@export` of a rule that takes or returns one gets a warning at the `@export` line, and the rule is not deployed:

| the input or result is...                                        | the warning says                                                          |
| ---------------------------------------------------------------- | ------------------------------------------------------------------------- |
| an [EVENT](../regulative/EVENT.md)                               | `an EVENT`                                                                |
| a `DEONTIC`, a contract rule                                     | `a DEONTIC, a contract rule`                                              |
| a `FUNCTION FROM ... TO ...`                                     | `a function`                                                              |
| a type variable, in a rule that works for any type               | ``of the type variable `...`, so the rule is generic``                    |
| a type itself, as in `GIVEN a IS A TYPE`                         | `a type, so the rule is generic`                                          |
| a result with no `GIVETH`, whose type L4 cannot work out         | `of a type that L4 could not work out from the rule`                      |
| any other built-in type that has no JSON form yet                | ``of the type `...` ``                                                    |
| a record with a field of one of those types                      | ``of a record type `...` whose field `...` is ...``                       |
| a type with a constructor that has a field of one of those types | ``of a type `...` whose constructor `...` has a field `...` that is ...`` |
| a `LIST OF` one of those types                                   | `a list whose elements are each ...`                                      |
| a `MAYBE` of one of those types                                  | `a MAYBE whose value is ...`                                              |
| an `EITHER` with one of those types on one side                  | `an EITHER one of whose sides is ...`                                     |

The same goes for one of those types named through a type that you declared as another name for it.
A type that you declare to take a type (`DECLARE Box a HAS ...`) has no JSON form when what it is given has none, whether or not it uses it: `Box OF (FUNCTION FROM NUMBER TO NUMBER)` is refused, and the warning says ``of the type `Box`, given a function``.
A rule that builds or reads an `EVENT` inside its body, and does not name one in its inputs or its result, is published as usual.

A rule that gives back a `DEONTIC` is a contract: it says who must do what by when.
Contract rules cannot be deployed yet, so an `@export` of a contract rule gets this warning too, whether the result is the `DEONTIC` itself or holds one.
A contract rule that is refused is still evaluated where you write it, so its `#EVAL` and `#EVALTRACE` results still show.

It is a warning, so the rest of the file is not affected: `l4 check` and `l4 run` print it and still exit with status 0, the editor still shows the results of the file's `#EVAL`s and `#EVALTRACE`s, the refused rule's own included, and **Deploy** stays on.
The deploy preview, `l4 deploy`, `l4 batch`, `jl4-schema` and the service leave the rule out and deploy the file's other rules.
`l4 deploy` lists each rule it left out under `Left out`, with its file and reason, and exits with status 0; with `--json`, they are in a `refused` list.
The service gives the same reasons in a `refusedExports` field of the deployment's status, and a call to the left-out rule gets a `404` that says why.
If the deployment also exports a rule whose name matches it and that can be sent (in another file, or in the same file under a name a call addresses the same way, such as `` `who-acted` `` beside `` `who acted` ``), the service serves that one under the name: the entry in `refusedExports` carries `"nameServed": true`, and `l4 deploy` says that the name is still served.
When every exported rule of the deployment, in the file and in the files it imports, is refused, nothing is deployed, and `l4 deploy` prints the reasons and exits with status 1.
`@export default` is refused the same way.

**How to fix it:** Take the parts of the event as separate inputs, and build the event inside the rule if it needs one.
A helper that is not published can still take an `EVENT`:

```l4
DECLARE Party IS ONE OF alice, bob
DECLARE Act IS ONE OF ping, pong

GIVEN e IS AN EVENT Party Act
GIVETH A NUMBER
`event time` MEANS
  CONSIDER e
  WHEN EVENT p a n THEN n

@export When it happened
GIVEN who IS A Party
      what IS AN Act
      time IS A NUMBER
GIVETH A NUMBER
`when it happened` MEANS `event time` (EVENT who what time)
```

For a function, pass the values it would work on, and apply the function inside the rule.
For a contract rule, remove the `@export`.
For a generic rule, one written with `GIVEN a IS A TYPE`, write the type it is used at in its `GIVEN` and `GIVETH`, or publish a small rule that calls it at that type.

When the input is an `ASSUME` that the rule reads, and not a `GIVEN`, the second line says what to do with the `ASSUME`:

- It is a function, takes inputs of its own, or has another type in the table: "Define `g` with a DECIDE or MEANS instead of assuming it."
- Its type mentions a type variable, or is a record with a function in one field and a type that is itself assumed in another: "Use a NUMBER, BOOLEAN, STRING, DATE, TIME, DATETIME, a LIST or MAYBE of those, or a record or enumeration of them."
- It stands for a value of any type, as a placeholder: "`g` stands for a value of any type, so it is a placeholder and not an input. Define `g` with REFUSE instead of assuming it."

[ASSUME and @export](../types/ASSUME.md#when-an-assume-keeps-a-rule-from-deploying) shows each fix with an example.

---

<a id="lint-export-untyped-given"></a>

### An @export with an input that has no written type

**Warning:**

```
`is it positive` is published with @export, but its input `n` has no written type.
Write one in the GIVEN, so that the schema says what to send.
```

**What you wrote:**

```l4
@export Is it positive
GIVEN n
GIVETH A BOOLEAN
`is it positive` MEANS n > 0
```

**What went wrong:** `@export` publishes a rule as a web endpoint, and the schema of that endpoint tells a caller what to send for each input.
A `GIVEN` with no `IS A` has no written type, so the schema is not told what to send for it.
This is a warning, not an error: the rule is still published, the file still checks, and `l4 check` and `l4 run`, which both print it, do not fail on it.

**How to fix it:** Write the type in the `GIVEN`:

```l4
@export Is it positive
GIVEN n IS A NUMBER
GIVETH A BOOLEAN
`is it positive` MEANS n > 0
```

---

<a id="check-export-assume-reached"></a>

### An @export that reaches an ASSUME it cannot be given

**Warning:**

```
`scaled again` cannot be deployed, because it reaches the ASSUME `rate` through `scaled`.
An @export supplies an ASSUME only from its own file. Pass `rate` in as a GIVEN.
```

When the `ASSUME` is further away, the first line names the functions in order: "through `middle`, then `inner`".
When the exported function itself reads an `ASSUME` that an imported file declares, the first line says "it reads the ASSUME `rate`, which an imported module declares".

**What you wrote:**

A file `rates.l4`:

```
ASSUME rate IS A NUMBER

GIVEN n IS A NUMBER
GIVETH A NUMBER
`scaled` n MEANS n TIMES rate
```

and a file that imports it:

```
IMPORT rates

@export Scaled again
GIVEN n IS A NUMBER
GIVETH A NUMBER
`scaled again` n MEANS `scaled` n
```

**What went wrong:** a request gives values only to the `ASSUME`s of the exported rule's own file.
An `ASSUME` of that file becomes an input of the exported rule, whether the rule reads it itself or through another rule of the file; one that an imported file declares cannot.
`scaled` reads `rate` in `rates.l4`, so the request has no way to give it a value, and the rule would stop with "I needed to know the value of … but it is an assumed term".
So the rule is not deployed, as for [an input or result that cannot be sent](#an-export-with-an-input-or-result-that-cannot-be-sent-yet): the file still checks and runs, and the deploy leaves the rule out and deploys the file's other rules.

**How to fix it:** Pass the value in as a `GIVEN`, to the exported rule and to each rule between it and the place that needs the value:

```l4
GIVEN n IS A NUMBER
      rate IS A NUMBER
GIVETH A NUMBER
`scaled` n rate MEANS n TIMES rate

@export Scaled again
GIVEN n IS A NUMBER
      rate IS A NUMBER
GIVETH A NUMBER
`scaled again` n rate MEANS `scaled` n rate
```

If a `GIVEN` of the type of the `ASSUME` would be refused too, the second line of the warning says what to do instead.
For an `ASSUME` that is a function, whether its type is `FUNCTION FROM … TO …` or it takes inputs of its own, it says to define it:

```
`apply it` cannot be deployed, because it reaches the ASSUME `the test` through `passes`.
An @export supplies an ASSUME only from its own file; it does not take a function as an input. Define `the test` with a DECIDE or MEANS instead of assuming it.
```

A function cannot be sent as JSON, so it cannot be passed in as a `GIVEN` either: [an @export with an input of function type is left out too](#an-export-with-an-input-or-result-that-cannot-be-sent-yet).
Write the function out where you now assume it, and the rule deploys:

```l4
GIVEN n IS A NUMBER
GIVETH A BOOLEAN
`the test` n MEANS n > 0

GIVEN n IS A NUMBER
GIVETH A BOOLEAN
`passes` n MEANS `the test` n

@export Apply the test
GIVEN n IS A NUMBER
GIVETH A BOOLEAN
`apply it` n MEANS `passes` n
```

For the other kinds of `ASSUME`, the second line ends like this:

- An `EVENT`, a `DEONTIC`, or a record with a function in a field: the reason, then "Define `r` with a DECIDE or MEANS instead of assuming it."
- A type that mentions a type variable, or a record with a function in one field and a type that is itself assumed in another: the reason, then "Give `c` a type that can be sent, and pass it in as a GIVEN."
- A placeholder that stands for a value of any type: "`TBD` stands for a value of any type, so it is a placeholder and not an input. Define `TBD` with REFUSE instead of assuming it."

[ASSUME and @export](../types/ASSUME.md#when-an-assume-keeps-a-rule-from-deploying) shows each fix with an example.

Or remove the `@export`, if the rule is not meant to be published.
