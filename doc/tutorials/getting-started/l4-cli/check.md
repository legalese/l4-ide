# l4 check

Finds the errors in a file without running it. Use it when you want a quick yes or no: while you write, before you commit, or in CI.

```bash
l4 check FILE
```

## Example

```bash
l4 check late-fee.l4
```

```
Check succeeded.
```

When something is wrong, you see where and why. Here a rule adds `TRUE` to a number:

```
File:     broken.l4
  Range:    3:23-3:27
  Source:   check
  Severity: DiagnosticSeverity_Error
  Code:     check/type-mismatch
  Message:
    The second argument of PLUS is expected to be of type

      NUMBER

    but is here of type

      BOOLEAN
```

`3:23-3:27` is line 3, columns 23 to 27. [Error messages](../../../reference/errors/README.md) explains each error and how to fix it.

## What it checks

- The file, and every file it imports.
- Not the results: a failing `#ASSERT` passes `l4 check`. Use [l4 run](run.md) for that.

## When an imported file has an error

When a file your file imports has an error, nothing in your file is evaluated; an `IMPORT` that finds no module does not count as one, and `l4 run` still evaluates the rest of such a file, and then exits with status 1.
`l4 run` and `l4 check` fail, `l4 trace` says that evaluation failed, and `l4 lts`, `l4 explore`, `l4 prove`, `l4 coverage`, `l4 verify`, `l4 nlg`, `l4 export` and `l4 batch` refuse the file, whether the import has an error or finds no module; each prints the error and exits with status 1.
`l4 render` still writes its document, and then exits with status 1.
[An imported module has errors](../../../reference/errors/README.md#import-module-has-errors) has the details, and what else does not stop.
Files can't import each other in a ring; [Import cycle](../../../reference/errors/README.md#import-cycle) says how to fix one.

## Check a whole project

A file that imports the others checks them all. `l4 check` also takes several files at once, which is much faster when they import the same things:

```bash
l4 check rules/*.l4
```

[Several files at once](run.md#several-files-at-once) says what it prints.

[Manage rules in git and CI](../version-control-for-rules.md#check-every-change-in-ci) has a complete GitHub workflow.

## Options

| Option             | What it does                                                                                                       |
| ------------------ | ------------------------------------------------------------------------------------------------------------------ |
| `--json`           | prints `ok` and the messages as one JSON object                                                                    |
| `--max-memory MB`  | raises or lowers together the limits on very large rules (500); see [Very large rules](README.md#very-large-rules) |
| `--fixed-now TIME` | sets the time that `NOW` and `TODAY` use                                                                           |

## Exit status

| Status | Meaning                                                      |
| ------ | ------------------------------------------------------------ |
| 0      | the file is valid; there may be warnings                     |
| 1      | the file, or a file it imports, has an error or is not there |

## Related pages

- [l4 run](run.md): check a file and run its tests
- [Fix errors](../debugging-type-errors.md): how to read an error, and the ones that come up most
