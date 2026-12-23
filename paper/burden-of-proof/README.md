# The Burden of Proof in L4

A companion to the hub paper of the L4 papers ([`../icail/`](../icail/)).
Working title: _The Burden of Proof in L4: A Writer Monad over Negation as Failure, the Presumption as Monoidal Identity, and Proof as a Deontic Act_.

**Status as at 2026-12-09: a design-and-theory note with a worked case, drafted by moving Appendix A.5 to A.9 out of the hub paper.**
Nothing here has been submitted, and no venue has been chosen.
The book design places it in chapter 5 ([`../book/DESIGN.md`](../book/DESIGN.md), section 6).

## Where it came from

On 2026-12-09 Meng ruled that the burden-of-proof material of the hub paper's Appendix A, subsections A.5 to A.9, becomes a facet of its own.
It moved from `paper/icail/l4-icail.tex` at commit `807ddad7d9` of the branch `paper/icail-technical-overview`.
Appendix A.1 to A.4 (canonical PROLEG, the two modes, the walkthrough, first-order rules) stay in the hub.

What changed in the move, and nothing else:

- Section 1 (introduction), the abstract and Section 2 (the case) are new, and restate what A.1 to A.3 say that the rest depends on: the lease rulebase, the factbase, and Mode A against Mode B.
- Each pointer into the hub's body names the hub's section by title (`\hubsec`), because section numbers are not stable.
- Prose is one sentence per line.
  The moved paragraphs are otherwise as the June text had them, with the corrections recorded in [`../icail/CLAIMS.md`](../icail/CLAIMS.md).

## What exists, and what is design only

- Implemented: the burden monad in Haskell, `jl4-proleg/src/L4/Proleg/Burden.hs`, with the test suite `jl4-proleg-burden` (not run for this note); the same construct in L4, `jl4-proleg/l4/burden.l4`, whose four `#ASSERT`s pass.
- Implemented: proof actions as `PARTY ... MAY ... HENCE RECORD ...`, with `RECALL` reading the fact back (`listings/proof-action.l4`; the third `#TRACE` of its scaffold is fulfilled only if the fact is read back).
- Implemented: the record reads by valid time, so `RECALL` under `EVAL UNDER VALID TIME` selects the entry in force on a day (`listings/recall-bitemporal.l4`, run by `check.sh`). Its transaction stamp is one per evaluation, so within one run `EVAL AS OF SYSTEM TIME` hides every entry or none; `check.sh` checks that two entries of a run carry one stamp.
- Designed, not built: the answer-set image (Section 6; no emitter), and `resolve` as `established(F) AS OF (validTime, knownAt)`, a read of burden-bearing facts from the record (Section 7), and a transaction stamp per entry within a run, which `knownAt` needs; `resolve` does not read the record today, and the typed `EnvironmentState` schema is deferred.
- There is no translator from PROLEG to L4.

## The challenge to the monad claims, and what was done

A reviewer pass over the hub (recorded in `../icail/CLAIMS.md`, "Pass 2") challenged three claims of the moved Sections 3 to 5: that `MaybeT (Writer [Obligation])` accumulates, that the L4 record has monad operations, and that the unit law is exhibited.
Fix F2 (2026-12-09) acted on the second and third.
`burden.l4` defines no unit and no bind, so the paper no longer calls its combinators "monad operations" and no longer invokes a unit law; it attributes the presumption to the identity of the fold by which `conj` and `disj` combine truth values, and fix F14 corrected the claim that the two monoids share an operation.
Section 1 now says that the algebra of Sections 3 to 5 is stated and not verified.
It was not proved or tested: the Haskell tests cover the lease judgement, its ledger and `flipBurden` as an involution, and no monad law.
The first claim stands only as far as `conj` and `disj` go: they use `traverse`, so their ledger accumulates.
Whether the whole stack is a lawful monad has not been checked.
Read Sections 3 to 5 as a statement of the design and not as a verified theorem.

## Build and check

```sh
make en                  # pdflatex x3, bibtex, qpdf --linearize
listings/check.sh        # proof-action.l4, recall-bitemporal.l4 and jl4-proleg/l4/burden.l4, through `l4 run`
```

Put an `l4` at least as new as the tree first on `PATH`.
`check.sh` does not run the other two excerpted files, `jl4-proleg/examples/lease.pl` and `jl4-proleg/src/L4/Proleg/Burden.hs`; if either changes, re-read the `linerange` that prints it.
