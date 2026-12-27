# l4 ast

Prints how L4 parsed a file, as a tree. You need it only when you work on L4 itself, or on a tool that reads L4 code.

```bash
l4 ast FILE
```

## Example

The output is long: thousands of lines for a file of 20. Page through it, or search it:

```bash
l4 ast late-fee.l4 | less
```

It starts like this:

```
MkModule
    ( Anno
        { extra = Extension
            { resolvedInfo = Nothing
...
```

The file only has to parse, so this also works on a file with type errors. The tree's layout can change from one release to the next, so don't build on it. For a stable result, use `--json` with [l4 run](run.md) or [l4 check](check.md), or [l4 ontology](ontology.md).

## Exit status

| Status | Meaning                                          |
| ------ | ------------------------------------------------ |
| 0      | the file parsed                                  |
| 1      | the file could not be parsed; the errors say why |
