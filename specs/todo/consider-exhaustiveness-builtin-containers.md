# Exhaustiveness checking for LIST / CONTRACT / EVENT

What is built, for a first reader: `specs/as-built/consider-coverage.md`. Where this file differs from it, that page is right.

Status, checked 2026-12-29 against `unstable` 3e958e4345: for lists the check is built: a `CONSIDER` that leaves a case out gets the warning `lint/non-exhaustive-match`.
The promotion of that warning to an error (D7.4 below, ruled on 2026-09-06) is not built: such a file still checks and runs.
`main` gives no warning for a list.
A `DEONTIC` is still left out, as the entry on contracts says; an `EVENT` is checked now (smucclaw/l4-ide#905), so its entry below is out of date. `main` is ahead there: it also asks for the case of a `WAITUNTIL`, and `unstable` does not.

> **D7.4 (upstream #909): `PatternMatchesMissing` is promoted to a check ERROR — RULED
> 2026-09-06, subject to the hosted-deployment scan; not built.** The ruling, the 13-file / 52-golden
> migration and the amendments the adversarial pass forced are in
> `consider-exhaustiveness-scope-hardening.md`; this family's false-positive-freeness result is its
> precondition.

## Status

- **LIST: DONE** (commit `feat(typecheck): LIST exhaustiveness checking, via
oracle injection` on `mengwong/consider-exhaustiveness`).
- **CONTRACT: permanently excluded, by design** (documented at the exclusion
  site).
- **EVENT: sound to enable, blocked by an unrelated name-shadowing bug**
  (issue to file; see below). (True in July 2026; fixed since, and checked, but for the `WAITUNTIL`, which only `main` asks for.)

## How LIST was enabled (NOT the re-tagging plan this doc originally sketched)

The original plan here — re-tag `cons` from `Computable` to `Constructor` so
the `entityInfo` scan sees `[EMPTY, cons]` — was superseded by something
strictly smaller, found during the second adversarial design pass:
`desugarBranches` already desugars every `FOLLOWED BY` pattern into a guard
keyed by `consRef`/`consUnique`, and every consumer of the oracle compares
entries by `getUnique` (rendering by `getName`) only. So the oracle
(`constructorsInScopeFromEntityInfo`) simply **injects** the complete pair
`listUnique -> [emptyRef, consRef]` instead of deleting `listUnique`. `cons`
stays `Computable` — it is applied in expression position in prelude, so
re-tagging it would have broken that.

Rendering: missing cons cases are synthesized as `PatCons` and rendered in
surface syntax — ``WHEN `_` FOLLOWED BY `_` THEN`` — by the dedicated
missing-branch renderer (never the internal cons constructor name).

Partial-match policy that made this shippable (adjudicated across five
red-team reviews):

- **P5 — make remediable sites total**: prelude `minimum`/`maximum` over
  `LIST OF MAYBE NUMBER` gained `WHEN EMPTY THEN NOTHING`; `loop.l4`'s `tail`
  gained `WHEN EMPTY THEN EMPTY`.
- **P1 — `@nonexhaustive` decorator** for the genuinely head-partial trio (`at`,
  `maximum`/`minimum` over `NUMBER`): author-declared partiality suppresses
  the missing-branch warning for that definition only (redundancy stays on);
  runtime crash-on-EMPTY semantics unchanged.
- **P2 (ASSUME/TBD as bottom) was REJECTED**: a lazy assumed value that
  reaches an output boundary unforced reports SUCCESS (`<assumed:TBD>`),
  silently converting today's hard crash into a wrong-but-confident answer —
  unacceptable for a legal DSL. If in-language `unreachable` is ever wanted,
  that is a strict `panic` builtin, a separate language-design decision.
- **P3 (demote LIST warnings to SInfo) and P4 (defer) were rejected** as
  dominated: the blast radius was census-bounded to 6 sites in 2 CI files,
  all remediated above at uniform SWarn severity.

## CONTRACT: why the exclusion is permanent

The regulative/deontic values form an **open sum**: only `FULFILLED` has a
pattern form; obligations/operators (`ValObligation`/`ValROp`/`ValBreached`)
have none, and the regulative core matches contract values partially on
purpose. Any oracle set would be unsound in both directions — it would flag
load-bearing partial matches as incomplete AND certify unmatchable cases as
covered.

## EVENT: sound but blocked — issue to file

(Fixed since, smucclaw/l4-ide#905: the name can be written and `EVENT` is checked. This section is the record of the fault. That the scanned set is complete, as it says below, is wrong: a `WAITUNTIL` matches no branch that names a party or an act, and `main` warns of it.)

The scanned set for `EVENT` (just the event constructor; `WAIT UNTIL` is
`Computable` and delegates to it) is **complete**, so checking would be
sound. It stays excluded only because `initialEnvironment` claims
`NormalName "EVENT"` twice (`eventUnique` type at Environment.hs ~916,
`eventCUnique` term constructor at ~917; `Map.fromList` keeps the later
entry), so the `EVENT` type is unnameable in user annotations. **File as a
standalone issue**; the commit that fixes the shadowing should also drop
`eventUnique` from `builtinNonExhaustiveTypeUniques` and add fixtures.
