# Modal words

A rule that says what a party must, must not or may do prints with a word for each: _must_, _must not_, _may_ and, for a rule written with `DO`, _shall_.
A line `@modals` at the top of a module chooses other words for them, once, for the whole document that module prints.
Contracts differ on this: one says _shall_ where another says _must_, and one says _may not_ where another says _must not_.

The setting changes what `l4 render` and `l4 nlg` print, and nothing that is evaluated.

## An example

```l4
@modals must=shall must-not="shall not" may=can shall=will
IMPORT prelude

DECLARE Party IS ONE OF Tenant, Landlord

DECLARE Act IS ONE OF
  `pay the rent`
  `enter the flat`
  `keep a pet`
  `post a notice`

GIVETH A DEONTIC Party Act
`the rent duty` MEANS
  PARTY Tenant MUST `pay the rent` WITHIN 7
  HENCE FULFILLED
  LEST PARTY Landlord MAY `post a notice`

GIVETH A DEONTIC Party Act
`the pet ban` MEANS
  PARTY Tenant SHANT `keep a pet`

GIVETH A DEONTIC Party Act
`the notice duty` MEANS
  PARTY Landlord DO `post a notice` WITHIN 5
  HENCE FULFILLED
  LEST BREACH BY Landlord
```

`l4 render --format text` reads:

```text
1. The rent duty provides that Tenant shall pay the rent within 7. Failing that, Landlord can post a notice.

2. The pet ban provides that Tenant shall not keep a pet.

3. The notice duty provides that Landlord will post a notice within 5. Failing that, Landlord is in breach.
```

Without the first line it reads _must_, _may_, _must not_ and _shall_ in the same places.

## The line

```text
@modals slot=word slot=word …
```

- **A slot** is one of the four modals, spelled `must`, `must-not`, `may` and `shall`. `shall` is the modal a rule written with `DO` prints.
- **A word** is written bare (`shall`) or in double quotes (`"shall not"`). It is made of letters, marks, apostrophes and hyphens, and may be several words separated by single spaces when it is in quotes. It cannot hold a digit, a symbol, a quotation mark or `--`.
- **A slot you leave out** prints its default word: _must_, _must not_, _may_ and _shall_.
- **Where it goes.** On a line of its own, anywhere in the file. The top is where a reader looks for it.
- **Two lines** in one module are read in order, and the later line wins a slot that both name.
- **A trailing comment** starting with `--` is allowed after the pairs.

## What it changes, and what it does not

| What                                                                                                       | Changed by `@modals`                           |
| ---------------------------------------------------------------------------------------------------------- | ---------------------------------------------- |
| The modal in `l4 render` text, HTML and Akoma Ntoso                                                        | Yes                                            |
| The modal in `l4 nlg`                                                                                      | Yes (the `DO` word there is _do_ by default)   |
| The JSON form of `l4 render`                                                                               | Adds two fields; `modal` itself is not changed |
| `l4 run`, traces, `l4 explore` and every message that names a modal by its keyword (`MUST`, `SHANT`, `DO`) | No                                             |
| The words that lead into `HENCE` and `LEST` ("Once that is done,", "Failing that,")                        | No: they follow what the rule is, not the word |
| A sentence an author wrote in an `@nlg`                                                                    | No: the author's words are the author's        |
| The word that introduces a `PROVIDED NOT`, and any other word of the rendering                             | No                                             |
| A contract written as an argument inside another sentence, such as `wrapped (PARTY Tenant MUST …)`         | No: it prints its default words                |

**In the JSON form**, a clause for which the module chose a word carries `"modalWord"`, the word printed, and `"modalSetting"`, what chose it (`"@modals"`).
The clause's `"modal"` stays what it was ("must", "must not", "may" or "shall"), so a reader that sorts clauses by their modal still does.
A clause whose modal was not chosen carries neither field, and says what it said before the setting existed.
A later way of choosing words, such as a named dialect, would put its own name in `"modalSetting"`.

## Whose words count

Only the module being rendered chooses.
If `a.l4` imports `b.l4` and `b.l4` has an `@modals` line, rendering `a.l4` ignores it, and rendering `b.l4` on its own uses it.
When `a.l4` renders the imported rules it uses (`--include-imports`), they print in `a.l4`'s words, because one document has one set of words.
This is so that two modules cannot disagree about a document that holds both of them.

## What a chosen word is not

- **It is not translated.** In a document in another language, such as Hebrew, a modal you did not choose is worded by that language's phrasebook as before, and a modal you did choose prints exactly as you wrote it. Choose a word in the language of the document.
- **It does not change what the rule means.** `MUST` is still an obligation whose failure continues with `LEST`, whatever word is printed for it. A rule that prints _shall_ for a `MAY` is still a permission.
- **It is one word for a whole module.** There is no way to choose a word for one rule only.

## When the line is refused

A line that cannot be read is ignored whole, with a warning, and every modal prints its default word: [Malformed annotation](../errors/README.md#malformed-annotation).
It is never half read, so a mistake cannot print some of your words and some of the defaults without telling you.
These make a line malformed:

- no pair at all, or a pair with no word;
- a slot this version does not know, such as `dialect=plain`;
- the same slot twice in one line;
- a word with a digit, a symbol or a doubled space in it, or an empty one;
- a quotation mark that is never closed, or two pairs with no space between them;
- text after the pairs that is not a `--` comment.

A newer version of L4 may add a key to the line. An older version then ignores the whole line, with this warning, and prints its default words; it does not guess at the key.

## What is not tested

This page's behaviour was tested through `l4 render` (text, HTML, Akoma Ntoso and JSON), `l4 nlg`, `l4 check` and the exact printer, on macOS only.
It is not tested on Windows, in the VS Code extension, in the browser editor's render tab, in a WebAssembly build, or by `l4 explore`, `l4 lts` and the state-graph and BPMN exports, which print the source keywords or their own words and do not read the setting.
One Hebrew module covers the Hebrew phrasebook.

## Where this is going

`@modals` is the first, smallest step: one place in the source, once per module.
A dialect is a larger idea, and is proposed, not built: a named table of synonyms, kept as data outside the module, from which a document takes its words, so that one firm's drafting style is chosen by name.
The line is written as `slot=word` pairs, and its output names the setting that chose a word, so that a dialect can be added without changing the lines that exist.
The design is in `specs/todo/NLG-TNR-ROUNDTRIP-SPEC.md`, section 2.8.

## See also

- [@nlg](nlg.md): the wording of a definition, a rule or an act, which this setting does not touch
- [Obligations, permissions and prohibitions](../regulative/README.md): the modals themselves
