# l4 lint

`l4 lint` is L4's semantic linter: it checks what your file means, not its style or layout, and today it runs one check.
`l4 lint myfile.l4` reads the statute's own words in your file (the `@ref` citations, the decision names and the quoted text in the bodies) and checks that a provision that says "subject to section 6" actually asks the decision for section 6.
It prints what it finds and exits 0 whatever it finds; `--strict` makes a finding exit 1.
A file it cannot check (missing, unreadable, or one that `l4 check` would fail, its imports included) is named on standard error and counted in the last line, the other files are still reported, and the command then exits 1 with or without `--strict`, because nothing was verified for that file.
A directory stands for the `.l4` files under it.
`--all` also lists the mentions that raised no finding, and `--json` prints the records as a JSON array.
See [Does the encoding keep its "subject to"?](../../../reference/lint/overrides.md).
