# Entry probes

Each `.l4` file here is the whole of one test that an entry of [source-patterns/](../source-patterns/), or a step of the `encoding-a-subject` skill, cites.
A file is named for what cites it: `e5-12-…` belongs to entry 5.12, in [05-duties-powers-consequences.md](../source-patterns/05-duties-powers-consequences.md), `enc5-…` to step 5 of `encoding-a-subject`, and `enc6-…` to step 6.
The wording in every file is invented, and no real contract's text is reproduced.
Comments in a file say what each trace should give, so that a re-run can be checked against the entry.

Run a file with `l4 run <file>`, or with `l4 render --format text <file>`, `l4 state-graph --dominators <file>` or `l4 explore <file>` where its header says so, using an `l4` at least as new as the tree.
Some files here put `AT (Date …)` timestamps in a `#TRACE` or use `WITHIN … OF`, which `unstable` reads and `main` does not.
On `main` 1.7.116 (2026-12-17), `l4 check` fails `e5-12-mustbe.l4` and `e5-12-operator.l4` at `WITHIN … OF` (`parse/unexpected-OF`) and `e5-12-relative-role.l4` at its DATE timestamps (`check/type-mismatch`); it passes `e5-12-may-hence-lapse.l4` and `e5-12-chain-render.l4`.
It also passes `enc5-unused-parameter.l4` and `enc6-who-owes-what.l4`, and passes `e2-2-partial-order.l4` on the `main` builds 109, 112, 113, 115 and 116 but not on 98, 99, 102 or 108, which have no `REFUSE`.
A file that uses plain numbers (`e5-12-may-hence-lapse.l4`) is read by both, and its header says what each gives.
The `e5-13-…` files use the state ledger, which `main` 1.7.116 does not read: `l4 check` rejects all three with `parse/unexpected-open-paren` on the line that holds `RECALL ALL`.
The `e5-14-…`, `e5-15-…` and `e5-16-…` files belong to entries 5.14, 5.15 and 5.16, and the same builds read them as follows (each run on 2026-12-17, one build at a time).
`e5-14-receive.l4` is read by `unstable` only: `l4 check` on `main` 1.7.116 stops at `WITHIN 14 OF` with `parse/unexpected-OF`.
`e5-14-receive-typed.l4` is the one file here that fails by design: `l4 check` on `unstable` exits 1 with `check/regulative-actor-mismatch`, and on `main` 1.7.116 it answers `Check succeeded.`
`e5-15-offer.l4` is read by both builds with the same verdicts on every assertion and trace; the two print the `PROVIDED` guard of a waiting or breached duty differently (parentheses round the guard on `unstable`, none on `main`).
`e5-16-route.l4` is read by both builds, and twelve of its nineteen traces give the same verdict and name the same party on both.
The other seven are the silence traces of the only-route permission (R3), the permitted refund (R5), the permission against an owed refund (R6), the permission whose lapse owes the refund (R7) and the refund the Passenger asks for (R8), and the two refund traces of R7.
Two things cause it.
A lapsed permission continues with its `HENCE` on `main`: the silence traces of R3 and R7, and R7's two refund traces, print the waiting carry duty, R7's with its `LEST` arm.
And `main` keeps a lost `ROR` alternative in the printed result, as its breach `OR` the remaining obligation, where `unstable` prints the remaining obligation alone: R5 prints `DEONTIC BREACHED` (Passenger, deadline 7) `OR` `PARTY Operator MAY refund the fare HENCE FULFILLED`, R6 prints the waiting carry duty (its permission lapsed) `OR` `DEONTIC BREACHED` (Operator, refund, deadline 14), and R8 prints the Passenger's breach `OR` the residual `MAY ask`.
The breach of a `SHANT` is worded differently on the two ("violated the prohibition binding party" on `unstable`, "surpassed the deadline of party" on `main`).
`l4 state-graph --dominators`, which that file exists for, is on `unstable` only: `main` 1.7.116 answers `Invalid option`.
`e5-16-route-data.l4` is read by both builds with the same results.
`e5-16-route-explore.l4` uses `COMMIT`, which `main` 1.7.116 rejects with `parse/unexpected-IS`, and `l4 explore`, which `main` 1.7.116 does not have; the commands to run on it are in its header, with the exit status each gives.

The `e5-17-…` and `e5-18-…` files belong to entries 5.17 and 5.18 and are read by `unstable` only, from 2026-12-27.
On `main` 1.7.119 (run on 2026-12-27), `l4 check` stops at the first `WHEN` of `e5-17-ending.l4` with `parse/unexpected-WHEN`, and does not find the library that `e5-18-lasting.l4` imports.

This folder is not the dialect census.
[dialects.md](../dialects.md) describes `dialect-probes/`, which holds the files that census runs over both compilers; its counts do not include these.
