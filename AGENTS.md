# Repository Guidelines

## Working on L4

L4 is a layout-sensitive, strongly typed language for executable legal rules. In `jl4-core/src/L4/`, `Parser` builds the `Syntax` tree, `TypeCheck` applies `Desugar` rewrites and resolves mixfix calls, and `EvaluateLazy` produces results and traces. The standard library lives in `jl4-core/libraries/`.

The CLI and schemas live in `jl4/`, the VS Code extension and Svelte editor in `ts-apps/`, and shared RPC and visualization libraries in `ts-shared/`. The native project includes the MLIR backend and PROLEG translator. The WebAssembly interpreter uses a separate Cabal project. See the [package map](README.md#repository-layout), [native project](cabal.project) and [WASM project](cabal-wasm.project).

Use GHC 9.10.2, Cabal 3.10+, Node 24 and Graphviz `dot`. For Nix, use `nix-shell nix/shell.nix`. Indent Haskell and Cabal with two spaces. Follow workspace ESLint and Prettier settings. Use the pinned Prettier 3.4.2 and reserve `npm install` for dependency changes.

```sh
cabal build all                       # Native Haskell packages
npm ci && npm run build               # TypeScript workspaces via Turborepo
cabal run l4 -- check file.l4         # Type-check
cabal run l4 -- run file.l4           # Evaluate
cabal run jl4-repl -- file.l4         # Interactive REPL
npm run lint && npm run check && npm test
```

Before every commit, run `npx prettier@3.4.2 --write --ignore-unknown <changed files>`, after `npm ci` if any of them is under `ts-apps/` or `ts-shared/`. Before pushing, run the [branch check](#30-branch-verification). CI checks formatting across the repository. [PR checks](.github/workflows/pr-checks.yml)

Older source comments and specs cite these numbered sections under the name `CLAUDE.md`. Use `git log -p -- AGENTS.md CLAUDE.md` to find the wording at an earlier revision.

## 1. Repositories, branches and releases

File issues in `legalese/l4-ide`. Issues filed before 2026-12-17 were in `smucclaw/l4-ide` and are cited with that prefix, because their numbers overlap those of `legalese/l4-ide`. Push feature branches and open PRs against `legalese/l4-ide:unstable`. Use descriptive commit subjects such as `docs: explain CLI exports`. Describe what changed, report checks and link any issue. Check CI after about ten minutes and address failures and feedback.

Keep `main` releasable. Promote reviewed topics from `unstable` to `main` in separate PRs. For a stable extension, service and LSP release, dispatch `main-tag.yml` on `main`. The workflow creates its own tag. A tag pushed by hand runs nothing. Standalone `l4` and `jl4-lsp` prereleases ship from `unstable` through `legalese/prereleases`. Anything merged to `unstable` can reach users at the next prerelease, so “not released yet” is no defence for a known defect. State which release track you mean. [Release model](specs/todo/RELEASE-MODEL-SPEC.md)

### 1.0 Publishing authoring skills

Edit `skills/<name>/` here.
The entries under `.claude/skills/` are symlinks.
The plugin is published from `plugins/l4-computational-law/` on `main`, and `legalese/legal-formalization-resources` lists it from there (its PR #24).
In this tree, since the sync of `main` into `unstable` (#1121), that folder is kept by hand and not generated from `skills/`: the generator refuses it, because its `README.md` lacks the notice described below.
A release zips `writing-l4-rules.skill` and `l4-plugin.zip` from that folder, and `encoding-a-subject.skill` from `skills/` (`.github/workflows/main-tag.yml`).
The two copies of `writing-l4-rules` differ (`skills/` has the longer `SKILL.md` and a `references/` folder), so an edit under `skills/writing-l4-rules/` reaches no release until it is carried into `plugins/l4-computational-law/skills/writing-l4-rules/`.
Thomas ruled on 2026-12-18 that no bundle is generated into that repository any more: `etc/build-plugin-bundle.mjs` refuses an output directory or a `--marketplace-root` in a git clone of it, before it writes anything.
The generator empties its output directory except for `.git` and does not keep anything else you put there, so regenerating in place deletes your own files too: name only a directory it generated, never the clone's root.
Before it deletes anything it refuses an output path that contains `..` or is a symbolic link, and, when `--marketplace-root` is given, one that does not lie inside the marketplace root once both paths are resolved.
It also refuses a directory that holds files unless it is a bundle it generated, which it recognises by a `plugin.json` named `l4-computational-law` and a `README.md` that begins with the title and the "This directory is generated" notice the generator writes, all three together.
It refuses any directory that holds `etc/build-plugin-bundle.mjs`, which only an l4-ide checkout has.
A missing directory, an empty one and one holding only `.git` are accepted.
It writes the marketplace files under the marketplace root and replaces only this plugin's entry in them, and it reads them first, so a file that is not valid JSON stops the run with nothing changed.
Omitting the release flag removes the installer.
Check for `NO INSTALLER EMITTED` if the release shelf is unreachable.

The copies are identical only just after a regeneration.
Compare with the source commit recorded in the bundle README to distinguish a stale bundle from a hand edit.
Resolve citation failures and check canon references with `node etc/check-canon-citations.mjs --dir <bundle>/skills <bundle>/specs`, where `<bundle>` is the plugin's directory.
State which checks require the source checkout.
The bundled skills omit compiler sources.
The private pipeline skill, `running-the-l4-pipeline`, lives with `legalese/l4-pipeline` under the optional, ignored `etc/go/` checkout and has its own CI.
Meng ruled on 2026-09-26 that it is not shipped in the plugin, which was then published as `legalese/l4-plugin`.
The ruling is recorded in `specs/todo/PLUGIN-DISTRIBUTION-PROPOSAL.md` on the `ci/skills-layout` branch, and that spec was not on `unstable` on 2026-12-04.

### 1.1 Closing resolved issues

After merge, close resolved issues manually in `legalese/l4-ide` with a comment naming the merged PR, because pull requests merge into `unstable` and GitHub’s closing keywords fire only on the default branch, `main`.

### 1.2 Optional external tools

Use a local `smucclaw/dmnmd` checkout as optional validation evidence. Keep the community build independent of it.

## 2. Worktrees

Keep the reference checkout on `unstable` and use one worktree per feature branch. Use `git worktree list` to locate an existing one. Choose where to put new worktrees on your own machine. This example uses a sibling directory.

```sh
git worktree add -b docs/cli-guide ../cli-guide origin/unstable
```

Keep machine paths in personal agent instructions, such as `~/.codex/AGENTS.md` or `~/.claude/rules/`. Keep this guide portable.

### 2.1 The build lock

Each worktree owns its `dist-newstyle`. Run one Cabal build or test at a time per worktree, except that `etc/verify-branch.sh` runs its test suites together after its serial builds, on the evidence of two runs (§3.0). Concurrent jobs in one worktree can collide on `.o.tmp` files. Wait for the actual process ID or its completion file. A process-name search can match the waiting shell itself. Separate worktrees can build concurrently.

### 2.2 Cloud sessions

Check clone depth and toolchain paths before relying on history or starting a build in a cloud session. [Cloud setup](specs/CLOUD-SESSIONS.md)

## 3. Build and test conventions

Treat GHC warnings as errors. Core packages use `NoFieldSelectors` and `OverloadedRecordDot`. Use `record.field` for field access. Run the Hspec suites with `cabal test all`. The TypeScript workspaces use Vitest or Node’s test runner with `*.test.ts`.

### 3.0 Branch verification

Run `etc/verify-branch.sh <absolute-worktree-path>`. Name the tree there rather than relying on an earlier `cd`: a shell’s working directory can change between commands in an agent harness, and runs have gone green on the wrong tree that way. The script defaults to `origin/unstable` and prints the worktree and commit tested. Use `--base <ref>` for a different comparison. `--quick` skips `jl4-test`, which took 602 s on nye run alone as one process (2026-12-02). `--serial` runs everything one after another: the build, `jl4-test` as one process, the other four suites, the probes, then the file and node checks. The script builds the tree, runs selected suites, checks corpus goldens and the canon mirror, validates docs with the built CLI, and checks formatting on changed files. Read its summary for skipped suites, unavailable tools and path-specific probes. CI also exercises TypeScript, other Haskell suites, engines, WASM and Nix. Add a `Claude-Session:` trailer to commits with a Claude co-author trailer. [Branch check](etc/verify-branch.sh)

By default the test suites run at the same time, after one serial `cabal build` of all of them, and the file and node checks run beside the build and the suites. That is four `cabal test` processes (`l4-lsp-test`, which starts `l4 lsp`, is the fourth; every full-gate run measured here had three), and `jl4-test`'s four slices run directly, in one worktree at once, which §2.1 warns against in general: each was built by the serial `cabal build` first and so should have nothing left to compile (nothing in the gate checks that), and every suite passed in both default full-gate runs on nye on 2026-12-02, but that is two runs and not a proof, and `l4-cli-test` itself calls `cabal list-bin` while the others run. `jl4-test` runs as four processes chosen by hspec example path (`canon`, `oknotcanon`, `prettylayout` and `rest`, where `rest` takes whatever the other three do not). The gate fails unless their four example counts add up to the count `jl4-test --dry-run` gives, and fails if any of the three named slices selects no examples, because a slice that selects nothing exits 0 and its examples would then run in another slice (`oknotcanon` or `rest`) with the sum unchanged. On a host with fewer than 8 logical processors (`getconf _NPROCESSORS_ONLN`) the four `jl4-test` processes start after the other suites have finished instead of beside them, because on lhs (4 cores), in October, they made `jl4-service-test`'s batch examples time out (recorded only in the script's comment, with no log); those examples have taken their limits from the machine since #873 (2026-11-24, UTC), and the rule has not been re-measured since (the lhs runs below applied it; none ran the slices beside the other suites). `--serial` also runs `jl4-test` as one `cabal test` process instead of four slices and skips the slice check, so a failure that goes away under it came from running the suites together or from the slicing.

Measured on 2026-12-02 for the full gate on nye (10 cores), at the head `1d2705235` of the branch that carried this change: 791 s and 788 s by default, each started at once, because the measuring script's quiet check (no other cabal job and a one-minute load under 5) passed at its first reading, which was not saved, on a tree that was already built (the build took 1066 s and the test targets about 220 s, run first). `--serial` took 2259 s (2026-12-02) and 2926 s (2026-12-03), but both started on a host that was not quiet (the wait for a quiet host timed out both times, after 20 and 90 minutes), so read them as upper bounds and not as a ratio. Run alone on nye at the same head, `jl4-test` as one process took 602 s and its four slices 77, 78, 281 and 288 s, one after another (2026-12-02; the measuring script's quiet check ran before each slice but its reading was not saved, and the gaps before the runs, 32, 0, 0, 0 and 60 s against a 20-minute time-out, show that each start passed it), `jl4-core-test` 326 s and `jl4-service-test` 669 s, each started on a quiet host (2026-12-03), and `l4-cli-test` 873 s on a host that was not quiet (2026-12-03). The carried change recorded, for 2026-10-16: nye 964 s with `--serial` and 380 to 421 s by default; lhs 2080 s with `--serial` and 1129 to 1145 s by default. The nye figures above are December ones, at a later head. On lhs (4 cores, the shared warm tree, a memory cap of 6 GiB, 2026-12-05 UTC), at the head `bd76c7922c` of the branch that carried this change, the full gate passed every step three times (its logs also say that `check-canon-citations` left three `NOTES.md` citations unchecked for want of a canon checkout, and that the toolchain may not be the one the tree asks for): the default took 3654 s (that run also rebuilt what had changed, 194 s before the test targets), then `--serial` 5058 s, then the default again 3368 s, so on a built tree `--serial` took about 1.5 times as long, against about 1.8 in October; but the default took about three times its October time on lhs and `--serial` about 2.4 times, and why is not measured here either. In the default runs the four `jl4-test` processes ran after the other suites, as the 4-core rule says, and the scope's memory peak was 6 GiB, the cap, in the first default run, 5.5 GiB in the second, and 3.1 GiB for `--serial`. In the `--serial` run the suites finished at 1533 s (`jl4-test`, build included), 3191 s (`l4-cli-test`), 3863 s (`jl4-core-test`) and 4970 s (`jl4-service-test`), so on lhs `l4-cli-test` took 1658 s, `jl4-core-test` 672 s and `jl4-service-test` 1107 s. The one-minute load on lhs was 1.3 to 1.8 at the start and end of the last two runs, and the queue status that the session running them read during each (not saved in any log) listed no other running job, so the host is likely to have been quiet, but it was not watched throughout; the first run overlapped another job, not one of these three, which failed within seconds. The four slices add up to 724 s against 602 s for the whole, so the split costs about a fifth more work in total, why is not measured here, and the default gate has to wait for its slowest suite: `jl4-service-test` alone took 669 s on a quiet host, and `l4-cli-test` alone 873 s on a host that was not quiet, so which suite is the slowest on nye is not known. Why the default gate on nye took about twice as long in December as the October figure is not measured here.

### 3.1 Golden fixtures

```sh
export JL4_LIBRARY_PATH="$PWD/jl4-core/libraries"
cabal test jl4-test --test-options='--match "pattern"'
```

Set `JL4_LIBRARY_PATH` to this checkout's `jl4-core/libraries` when you run the golden suites by hand, as CI and `etc/verify-branch.sh` do.
The golden harness sets it to the bundled core libraries when you have not (`jl4/tests/Main.hs`, the `lookupEnv "JL4_LIBRARY_PATH"` block near the top of `main`), so the golden suites always run with it set.
With it set, the import resolver skips its detailed candidate accounting, which depends on the machine, so no golden captures it (`jl4-lsp/src/LSP/L4/Rules.hs`, the comment above `unless res.hasExplicitPath`).

Use this pin with the compiler built from the same checkout. Under `jl4/examples/`, use `ok/` for files that `l4 check` passes, `not-ok/tc/` and `not-ok/nlg/` for failures at the named stage, `legal/` for legal fixtures and `lsp/` for editor fixtures. Keep exploratory work in `experiments/`. The goldened globs are `ok/**`, `legal/**`, `canon/**`, `not-ok/tc/**`, `not-ok/nlg/**`, `not-ok/import/*-refused.l4`, `not-ok/import/unresolved-*.l4`, `lsp/semantic-tokens/**` and `lsp/hover/**` under `jl4/examples/`, plus `jl4-core/libraries/*.l4`. A `.l4` file elsewhere under `jl4/examples/`, including `docassemble/` and `openfisca/`, is in none of them and needs no `tests/` goldens. [Harness](jl4/tests/Main.hs)

Use an `l4` at least as new as everything it will parse: prelude, corpus and docs. A newer binary is usually fine; see the README for the exception. An older one does not report a version mismatch. It reports the newer source as broken, for example `could not find a definition` for an identifier inside the prelude, or a parse error at the token after an unfamiliar declaration. Rebuild it, or unset `JL4_LIBRARY_PATH` so that a newer prelude is not forced on it.

Delete only stale local expectations. The first `cabal test all` writes missing goldens and fails. Rerun, inspect the actual results and commit the validated `tests/*.golden` files with their fixture. Leave `*.actual` untracked. Never re-bless a golden inside the vendored `canon/` mirror. Change and re-bless the source in `legalese/commons`, then run `node etc/sync-canon.mjs --bump <sha> --ref <branch>`. After a merge involving a branch that moves files into canon, run `node etc/sync-canon.mjs --check` and read its output: rename detection can carry an edit into the mirror with no conflict and no failing test. Golden differences are reported separately from fatal source or file-set differences. If the pin is right, `--pull` restores its copies. [Mirror instructions](jl4/examples/canon/README.md)

Use a JDK 21 for `CAMUNDA_CHECK_JAVA_HOME` and clear the harness class cache when changing JDKs. Keep Markdown globs ending in two asterisks outside bold text, including bold lead-ins, so Prettier preserves them. [Camunda harness](etc/camunda-dmn-check/README.md)

#### 3.1.1 Machine-independent expectations

Check new goldens for absolute checkout paths. Local reruns reproduce those paths and can hide an error that fails elsewhere. Extend `mkPathScrubber` in the harness for a new path root. It already normalizes the library path, examples root, executable directory and XDG data store.

### 3.2 Source printers

Exact printing preserves concrete tokens and is guarded by identity tests and `*.ep.golden`. `L4.Print.prettyLayout` renders an AST for consumers including `l4 batch` and the REPL. Its corpus round-trip must parse and type-check without leaking inference variables. Fix the printer when a case fails. Use `JL4_PRETTY_DUMP_DIR=<dir>` to inspect filtered source. That dump omits `#EVAL` and `#ASSERT`.

#### 3.2.1 Evaluation differential for printer changes

When changing `L4.Print`, compare evaluation results for each original module and its unfiltered printed version. Snapshot the built `l4` outside `dist-newstyle` so relinking cannot invalidate both runs. With `JL4_EVALDIFF=1`, run the `jl4-test` binary filtered to `prettyLayout round-trip`, setting `jl4_datadir`, `jl4_core_datadir` and `JL4_LIBRARY_PATH` to this worktree’s directories. It writes `*.evaldiff.l4` beside each source for importer-relative resolution. Run both through the snapshot with the same `JL4_FIXED_NOW`. Check both runs produced their expected output before comparing `Result:` blocks. Some inputs deliberately exit nonzero. Remove generated `*.evaldiff.l4` files before and after the probe so they cannot enter the corpus globs.

`etc/verify-branch.sh` does not run this differential.
When `L4/Print.hs` is in the committed diff against `--base`, its summary says the differential is owed by hand, because the round-trip property alone will not catch a re-association bug.
The check looks only for `L4/Print.hs`: a change to `L4/Print/Layout.hs` or `L4/Print/Columnar.hs` raises no note.
A passing gate therefore does not cover the differential.

#### 3.2.2 Mixfix names

Run `restoreMixfixPatterns` wherever a whole module is printed. Change printed definitions and their call sites together. It restores only mixfixes defined in the module being printed. Imported operators use the `OF` form where their surface spelling cannot reparse on its own. A call written as a phrase is printed with the words it was written with, though, whichever module defines the rule (`mixfixCall`, which reached `unstable` with main's merge in #1265 on 2026-12-23), so two imported operators that share a head keyword, an arity and argument types stay apart, and `l4 batch` runs a module that calls both ([smucclaw/l4-ide#968](https://github.com/smucclaw/l4-ide/issues/968); the CLI test “keeps two imported mixfix operators that share a head keyword apart when it re-prints” guards it). Guard printer changes with the batch mixfix fixture and the evaluation differential. [Regression fixture](jl4/tests-cli/fixtures/batch-mixfix-shared-head.l4)

Before trusting printed output, list the head keywords a file defines more than once:

```sh
grep -oE '^`[^`]+`' <file> | sort | uniq -d
```

### 3.3 Claims of "never" and "always"

Some features tell a user about a run that did not happen, such as a note that one side of a contract “would” end in a breach.
Others promise that two paths always give the same answer.
Random tests are not enough for these: thousands of random contracts and three readings of earlier versions missed two ways in which the note in [#1679](https://github.com/legalese/l4-ide/pull/1679) could be wrong.

Before building one:

1. Write the claim as one sentence, with its conditions.
2. Read the code for a step that a proof of that sentence would need and the code skips. Turn each one into a small contract and run it. This is the cheapest step: on #1679 it found two faults that the tests and the readings had missed.
3. Give somebody the code and the plain-language description of the feature, but not your sentence. Ask them to write down what must be true, and compare the two.
4. Ask a maintainer whether the Lean model of the evaluator covers the constructs (the model is not public, 2026-12-31). If it does, have the claim stated and proved there, with one example that meets its conditions, one that refutes it without them, and a comparison with `l4` on generated contracts that include errors and refusals. If it does not, say so in the PR and leave the model as it is.
5. If the claim turns out false, change the rule and take the new one through steps 2 to 4 before building it. Count how often the feature would still speak.

In the PR, say what is proved, what is only tested, and what the model leaves out.
A proof is about the model, not the Haskell.
Skip these steps for wording, layout, speed, or a feature whose rule is still being argued.

### Extending the `l4` command line

The stock CLI calls `mainWith noExtensions`. Depend on `jl4:l4-cli` to add subcommands, export formats or `explore --emit` targets to your own executable. Cabal plans optional `etc/verify/*.cabal` packages for every target. A malformed package or unsolvable dependency blocks project planning. A compile error in an extension breaks `cabal build all` and branch verification. Recover with `mv etc/verify ../verify-aside`, repair the package and move it back. [Extension API and failure modes](jl4/app/L4/Cli/Extensions.hs)

## 4. Recording decisions

Start proposals in `specs/proposals/` and approved feature specs in `specs/todo/FEATURE-NAME-SPEC.md`. Record each ruling in its owning document in the same PR. Follow the spec’s numbering, mark a ruling `ANSWERED <date>, see §n`, give the evidence and record what review changed. Add regression fixtures. Move completed specs to `specs/done/` and preserve cited section numbers. [Spec workflow](specs/README.md)

### 4.1 Spec status headers

Date the status, distinguish proposals from shipped behavior and say what remains to land. When retaining a completed spec, explain who or what cites it. Correct guidance in the change that exposed the error.

## 5. Language and import behavior

Choose a different basename for a module and a library it imports. A same-name import can fail with a `GraphException`. The CLI and LSP probe the configured library directory, project root, importer-relative path, embedded library, XDG store and bundle. Setting `JL4_LIBRARY_PATH` removes the embedded tier. Pin local golden tests to this checkout’s standard library. For a downloaded binary, leave the variable unset to use the matching embedded library. The decision service resolves deployment files and its embedded standard library and ignores the variable. [Import resolution](specs/as-built/import-resolution.md)

`ASSUME` is uninterpreted. For executable rules, pass a record as a `GIVEN` input. Use descriptive identifiers like `` `the applicant` ``. Single-quote shell patterns containing L4 backticks. Follow the [rule-writing guide](skills/writing-l4-rules/SKILL.md).

## 6. Documenting features

Document each user-facing construct, command, annotation or backend before closing the work. A spec in `specs/` records why something was built and what was ruled. It is not user documentation and does not replace a `doc/` page. For new keywords, operators or types, update `doc/reference/` and its `GLOSSARY.md`. Explain what the reader can do, the external system involved and any refusals or limits. Use the reference for precise behavior, tutorials for tasks, courses for learning paths and concepts for explanations.

Give each topic one home. Maintain `doc/README.md`, section READMEs and relevant `SUMMARY.md` navigation. Fold short variants into parent pages, keep sidebars short and match page H1s to sidebar titles. Use relative links and record moved or merged slugs in `doc/redirects.json`. Prefer linked, compilable `.l4` examples. Run `./doc/test-docs.sh` with the worktree’s `l4` first on `PATH` to check links, anchors, examples, orphans and redirects. [Documentation style](doc/STYLE.md)

## 7. Retired vocabulary

Write for a first-time reader of legal rules. The retired term is **binder** (ruling of 2026-09-04). Meng’s reason:

> never "binder" — to lawyers a binder is a ream of paper with ink and holes.

Say “section `GIVEN`” or “rule `GIVEN`” for the construct and “input” for what it supplies. “Binding contract” is ordinary legal English.

Apply the 2026-09-05 scope ruling. In Meng’s words, the retired list is “excluded from the tutorial and cookbook guides, but if they find their way into a Diataxis theory reference we could allow that iff we appropriately introduce PLT alongside”. The noun is “a PLT term for variable binding or symbol binding” that “will mean nothing to a beginner L4 programmer”. Tutorials, courses and cookbook guides exclude the retired noun. Reference and concept pages may introduce it with plain wording first, followed by the defined technical term and its programming-language context. Review reference pages manually. CI sweeps the learning materials. Verbatim diagnostics, code and link targets are exempt. Where prose must quote a retired term, use `<!-- RETIRED-TERM-OK: reason -->`. Update pages quoting a diagnostic in the same PR as a wording change.

Add a retired term only with a dated ruling and its owning source. “Discharge” and “assumed term” remain current. Keep `NonDistinctQuantifiers` precise when revising diagnostics. [Retired-term checker](etc/check-retired-terms.mjs) · [Writing style](doc/STYLE.md)
