# l4 render

Turns rules into a document that anyone can read. Use it to review rules with people who don't read L4, or to compare them with the original text.

```bash
l4 render FILE -o DOCUMENT.html
```

It is the same document as the **Render** tab in VS Code. L4 writes it from your rules alone, without AI, so the same file always gives the same text.

## Example

For a web page, using [the example file](README.md#try-it):

```bash
l4 render late-fee.l4 -o late-fee.html
```

Open `late-fee.html` in a browser to read or print it, or save it as a PDF from there.

For plain text in the terminal:

```bash
l4 render late-fee.l4 --format text
```

```
Late fees
=========


§ 1  Provisions

1. Late fee is:
    | Condition                                | Result                |
    |------------------------------------------|-----------------------|
    | days overdue is at most 0                | 0                     |
    | otherwise, if days overdue is at most 30 | invoice amount × 0.02 |
    | otherwise                                | invoice amount × 0.05 |
```

Does a sentence read badly? [Fix wording with @nlg](../../natural-language-functions/fix-wording-with-nlg.md) has the fix for each kind.

## Choose what goes in

By default, the document holds the file's own rules, with numbered sections and clauses. Rules from imported files are left out.

| To                                    | Add                                           |
| ------------------------------------- | --------------------------------------------- |
| add the imported rules this file uses | `--include-imports`                           |
| add those of one imported file only   | `--include-import NAME`                       |
| add everything, used or not           | `--include-unused`                            |
| start with a table of contents (HTML) | `--toc`                                       |
| leave out section or clause numbers   | `--no-number-sections`, `--no-number-clauses` |
| use another language                  | `--lang he`                                   |

`--lang` uses the wordings you wrote for that language, such as `@nlg:he` for Hebrew. In `html` it also sets `<html lang=…>` and, for a right-to-left language, `dir="rtl"`, and in `akn` the language of the FRBR Expression URIs. A rule without one keeps its default wording. See [One encoding, several languages](../../natural-language-functions/optimising-natural-language-generation.md#one-encoding-several-languages).

## Formats

| `--format` | What you get                                                                   |
| ---------- | ------------------------------------------------------------------------------ |
| `html`     | a web page, ready to share (the default)                                       |
| `text`     | plain text                                                                     |
| `akn`      | [Akoma Ntoso](http://www.akomantoso.org), the XML standard for legal documents |
| `json`     | the document's parts, for a program that lays it out itself                    |
| `plan`     | JSON that lists the rules in the file and its imports, and which ones are used |

`xml` is accepted as another name for `akn`.

`-o FILE` (or `--output FILE`) writes the document to a file; without it, it goes to standard output. If your rules use `NOW` or `TODAY`, `--fixed-now TIME` sets the time.

## Exit status

| Status | Meaning                                                                                    |
| ------ | ------------------------------------------------------------------------------------------ |
| 0      | the document is written                                                                    |
| 1      | the file has an error, or an imported file has one; then the document may still be written |

## Related pages

- [Make rules read like law](../../natural-language-functions/optimising-natural-language-generation.md): name and lay out rules so they render well
- [l4 nlg](nlg.md): the same for a file's tests
