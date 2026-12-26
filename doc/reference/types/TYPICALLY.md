# TYPICALLY

**`TYPICALLY` has been removed from L4.**
A file that still uses it does not check: the checker reports an error for each use, with the code `check/typically-removed`.
The words are still read, so that an old file gets an explanation and not a parse error.

The first line of the error is:

```
TYPICALLY has been removed from L4. Write the usual value in the rule instead, or require the input.
```

Its second line says which input or field carried the usual value, and its third says what to write there.
Its last line is the address of the page [Defaults without `TYPICALLY`](defaults-without-typically.md).

`TYPICALLY` gave an input, a record field or a field of a choice a usual value that a case could leave out.
Where that value is wanted now, write it in the rule:

- **An input a caller may leave out:** make the input a `MAYBE`, and write the usual value in the rule with a `CONSIDER` that has a `WHEN NOTHING THEN <value>` branch and a `WHEN JUST v THEN v` branch, each on its own line.
- **A record built with its usual values:** write every field wherever the record is built.
- **A value on a section `GIVEN`:** write a plain definition (`name MEANS <value>`), or make it an input of each rule that needs it.

Each recipe, with a file you can run and what changes when you move to it, is on [Defaults without `TYPICALLY`](defaults-without-typically.md).
The page for the other removed word is [`WITHAL`](WITHAL.md).
An `l4` built before this change still reads `TYPICALLY` as it did, so an old file keeps its meaning there.
