# l4 format

Prints a file exactly as it is written. It does **not** tidy up the layout: the output is the same as the input, comments and line endings included.

```bash
l4 format FILE
```

## When to use it

- **To find out whether a file parses,** before you look at anything else:

  ```bash
  l4 format late-fee.l4 > /dev/null && echo "it parses"
  ```

- **To test a tool** that reads or writes L4: what comes out should match what went in.

For everyday checking, use [l4 check](check.md). `l4 format` does not look at types, so a file that passes here can still have errors.

## Exit status

| Status | Meaning                                                 |
| ------ | ------------------------------------------------------- |
| 0      | the file parses, and is printed                         |
| 1      | the file does not parse; the errors are printed instead |

## Related pages

- [Layout](../../../reference/syntax/README.md#layout): how to indent L4
