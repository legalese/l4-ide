# l4 list-exports

Lists the `@export` rules of one or more files, one JSON line a file. A rule that takes no input, such as a named fact of a contract, comes with its value.

```bash
l4 list-exports FILE...
```

Each line has `schema`, `file`, `ok`, `diagnostics` and `exports`. Each export has a `name`, `description`, `default`, `returns`, `params` and `status` (`success`, `needs input`, `error`, `refused`, `undetermined` or `not exportable`); a `success` has a `value`. Only the file's own `@export` rules are listed, not those of a module it imports.

It also takes `--max-open`, `--max-steps`, `--eval-timeout` and `--max-eval-memory-mb`: see [Stopping a line that runs too long](run.md#stopping-a-line-that-runs-too-long).

## Exit status

| Status | Meaning                                                            |
| ------ | ------------------------------------------------------------------ |
| 0      | every file checked and no export came to `error` or `undetermined` |
| 1      | otherwise                                                          |

## Related pages

- [l4 batch](batch.md): run one rule on many cases
- [Deploy your rules](../../deploying-rules/exporting-rules-for-deployment.md): `@export`
