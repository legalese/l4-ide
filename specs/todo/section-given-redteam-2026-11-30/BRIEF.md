# Red-team brief: section GIVEN as factoring, props as filling

You are one of five independent adversarial reviewers of a language-design proposal for L4, a typed, lazy, functional language for encoding law (Haskell implementation, GHC 9.10).
Your job is to find what is wrong with the proposal, not to improve its prose.
A finding that the proposal survives is worth reporting too, but only with the attack you tried and why it failed.

## What to read

- The proposal: `/Volumes/transcend/src/l4wt/section-given-factoring/specs/todo/SECTION-GIVEN-FACTORING-PROPOSAL.md` (read all of it first).
- The design it would replace and the rulings it would amend:
  `specs/todo/PROPS-REDTEAM-2026-09-03.md` (the adopted position; §2.3 is the argument against a caller's GIVEN flowing to a callee; §5 lists rejected alternatives with their witnesses — any attack or defence that re-proposes one of them must meet its witness),
  `specs/todo/IMPLICIT-PROPS-DESIGN.md` §11 (rulings R0–R14, R-X1–R-X4; §11.19 the cross-IMPORT hole),
  `specs/todo/PROPS-SCOPE-HANDOFF.md` (Meng's original idea),
  `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2 (U1).
- The user documentation: `doc/reference/syntax/section-given.md`, `doc/tutorials/section-given/what-a-section-needs-to-know.md`, `doc/reference/syntax/field-opening.md`.
- The code: `jl4-core/src/L4/Discharge.hs`, `jl4-core/src/L4/Desugar.hs` (`desugarSectionGivens`, line ~958), `jl4-core/src/L4/TypeCheck.hs` (named application `inferAppNamed`/`supplyAppNamed`, section binder resolution), `jl4-core/src/L4/EvaluateLazy/Machine.hs:6050-6200`.
- Repo conventions: `/Volumes/transcend/src/l4wt/section-given-factoring/CLAUDE.md`.

All paths without a leading `/` are relative to the worktree `/Volumes/transcend/src/l4wt/section-given-factoring` (a checkout of `origin/unstable` at `5854b575c`).

## Past rulings are evidence, not constraints

The language owner (Meng) said on 2026-11-30: "If we need to revisit rulings as part of making this design work, I'm very open to that. We can treat all the work that has been done to date as basically an exploration — 'plan to throw one away'."
He also said: "maybe we should have designed the language to be named-parameters and not positional, from the beginning" (the proposal's §3.5 and fork F8).
So judge the design on its merits.
Where it conflicts with a past ruling, do not count the conflict itself against it; count the ruling's witness or measurement, if it still holds against the new design.
Where making the design work needs a ruling revisited, name the ruling and what should replace it.

## Rules

- **Read-only.** Do not edit, create or delete any file in any repository. Do not run `cabal` (another build in the tree would collide). Do not commit, push, comment on GitHub, or file issues.
- You may write scratch files only under `redteam/<your-id>/`.
- To probe CURRENT behaviour, use the snapshot binary `redteam/l4-snapshot` (built from `unstable` with no core change since), never the `l4` on PATH (it is two months old). Leave `JL4_LIBRARY_PATH` unset. Put probe files in your scratch folder. `l4-snapshot check f.l4`, `l4-snapshot run f.l4`.
- The proposal is not built. You cannot run it. Where you claim the proposal gives some answer for some program, say that it is your reading of the proposal's rules, and quote the rule.
- `gh issue view <n> --repo smucclaw/l4-ide` is allowed for reading issues.
- Every factual claim cites what you checked: `file:line`, a command and its output, an issue number. A recollection is not a claim. Claims about other languages (Scala, Haskell, Lisp, Kotlin, Nix, OCaml, React) must be precise about the mechanism; if unsure, say so rather than sharpen.
- Write your report, one sentence per line (markdown), to `redteam/<your-id>.md`.

## Report format

1. A verdict line: KILLS / WEAKENS / SURVIVES, for the proposal as a whole from your angle, with one sentence why.
2. Findings, most severe first. Each: id (`<your-id>-1` …), severity (fatal / serious / minor), the claim, the witness (an L4 program, a corpus `file:line`, a code path, a quote), whether it is silent (wrong answer, exit 0) or loud (an error), and the cheapest repair if one exists.
3. Per fork F1–F7 in the proposal's §6: your recommendation and the one reason that decides it.
4. What you tried that the proposal survived.

Your final message to the parent session: at most 250 words, the verdict, the top three findings, and the report path.
