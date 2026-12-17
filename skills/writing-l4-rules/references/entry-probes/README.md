# Entry probes

Each `.l4` file here is the whole of one test that an entry of [source-patterns/](../source-patterns/), or a step of the `encoding-a-subject` skill, cites.
A file is named for what cites it: `e5-12-…` belongs to entry 5.12, in [05-duties-powers-consequences.md](../source-patterns/05-duties-powers-consequences.md), `enc5-…` to step 5 of `encoding-a-subject`, and `enc6-…` to step 6.
The wording in every file is invented, and no real contract's text is reproduced.
Comments in a file say what each trace should give, so that a re-run can be checked against the entry.

Run a file with `l4 run <file>`, or with `l4 render --format text <file>` where its header says so, using an `l4` at least as new as the tree.
Some files here put `AT (Date …)` timestamps in a `#TRACE` or use `WITHIN … OF`, which `unstable` reads and `main` does not.
On `main` 1.7.116 (2026-12-17), `l4 check` fails `e5-12-mustbe.l4` and `e5-12-operator.l4` at `WITHIN … OF` (`parse/unexpected-OF`) and `e5-12-relative-role.l4` at its DATE timestamps (`check/type-mismatch`); it passes `e5-12-may-hence-lapse.l4` and `e5-12-chain-render.l4`.
It also passes `enc5-unused-parameter.l4` and `enc6-who-owes-what.l4`, and passes `e2-2-partial-order.l4` on the `main` builds 109, 112, 113, 115 and 116 but not on 98, 99, 102 or 108, which have no `REFUSE`.
A file that uses plain numbers (`e5-12-may-hence-lapse.l4`) is read by both, and its header says what each gives.
The `e5-13-…` files use the state ledger, which `main` 1.7.116 does not read: `l4 check` rejects all three with `parse/unexpected-open-paren` on the line that holds `RECALL ALL`.

This folder is not the dialect census.
[dialects.md](../dialects.md) describes `dialect-probes/`, which holds the files that census runs over both compilers; its counts do not include these.
