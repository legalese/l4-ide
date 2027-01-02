# Manage rules in git and CI

Keep L4 rules in git: repository layout, commits, review, automatic checks, and safe redeployment.

**Before you start:** [Test your rules](testing-your-rules.md), and basic git.

---

## Why legal rules belong in git

An `.l4` file is a legal text that happens to be executable. That makes version control more than an engineering habit:

- **The diff is the amendment.** When a threshold moves from 18 to 21, the git diff _is_ the amendment, line by line — reviewable by a lawyer, not just a programmer.
- **The history is the audit trail.** `git log` answers "what did the rule say on 3 March, and who changed it, and why" — the exact questions a regulator or court asks.
- **A tag is a version of record.** Tag the commit that was deployed; you can always re-run last year's cases against last year's rules.
- **A revert is a repeal.** Rolling back a bad change is one command, with the reversal itself on the record.

None of this works if rules live in a wiki, a shared drive, or someone's editor. Put them in a repository from day one.

---

## A repository layout

Keep it simple. A rules project needs little more than:

```
loan-rules/
├── README.md              # what these rules encode, which instrument, which version
├── rules/
│   ├── eligibility.l4     # one file per part/instrument, named after the source text
│   ├── repayment.l4       # rules + their §§ Tests sections
│   └── shared-types.l4    # DECLAREs shared across files (IMPORTed by the others)
└── .github/
    └── workflows/
        └── check.yml      # CI: l4 check and the tests on every pull request
```

Guidelines:

- **Mirror the source text.** One file per statute part or contract, with `§` sections matching the source's numbering, keeps every diff traceable to a clause.
- **Tests live with the rules.** Deployment publishes only the rules marked `@export`, so keep each rule's tests in the same file, in a `§§ Tests` section.
- **Shared vocabulary in one place.** If several files need the same `DECLARE`s, put them in one file and `IMPORT` it (a same-directory file can be imported by name).

---

## One legal change per commit

Because the diff is the amendment, cut commits along legal lines, not editing sessions:

- **One substantive change per commit.** Raising an age threshold and adding a new exemption are two amendments — two commits.
- **Separate substance from form.** Make layout changes, such as re-indenting or realigning a rule, in a commit of their own, so they never obscure a change of meaning.
- **Update the assertions in the same commit.** A rule change without its test change is an unreviewable claim.
- **Say why, cite the source.** The message should name the instrument and reason, not describe the syntax.

A well-cut commit reads like this:

```diff
 GIVEN `the applicant's age` IS A NUMBER
 GIVETH A BOOLEAN
 DECIDE `meets the qualifying age` IF
-    `the applicant's age` AT LEAST 18
+    `the applicant's age` AT LEAST 21

-#ASSERT `meets the qualifying age` 18
-#ASSERT NOT `meets the qualifying age` 17
+#ASSERT `meets the qualifying age` 21
+#ASSERT NOT `meets the qualifying age` 20
```

```
Raise qualifying age to 21 per Amendment Act 2025 s 3(b)

Effective 2025-07-01. Boundary assertions moved to the new threshold.
```

Anyone — including a reviewer who has never seen L4 — can see exactly what changed in the law and that the boundary tests moved with it.

---

## Review rule changes

Treat a pull request on a rules repo as an amendment bill:

1. **Read the diff as law.** Does the change say what the amending instrument says — and nothing else?
2. **Check the assertions moved.** New boundary values need new `#ASSERT`s on both sides of the boundary; changed obligations need updated `#TRACE` timelines.
3. **Let CI do the mechanical part.** Reviewers should never spend attention on "does it compile".

## Check every change in CI

This GitHub Actions workflow type-checks every rule file and fails when an assertion fails. It takes `l4`, and the z3 solver that `l4 prove` uses, from the Linux build of the VS Code extension, which is attached to each `l4-ide-build-…` release of [legalese/l4-ide](https://github.com/legalese/l4-ide/releases):

```yaml
name: check-rules
on: [pull_request]

jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Install l4
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          tag=$(gh release list --repo legalese/l4-ide --limit 50 --json tagName \
                  --jq '[.[] | select(.tagName | startswith("l4-ide-build-"))][0].tagName')
          gh release download "$tag" --repo legalese/l4-ide \
            --pattern 'l4-vscode-linux-x64-*.vsix' --output l4.vsix
          mkdir -p "$HOME/.local/bin"
          unzip -j l4.vsix 'extension/bin/linux-x64/l4' 'extension/bin/linux-x64/z3' -d "$HOME/.local/bin"
          chmod +x "$HOME/.local/bin/l4" "$HOME/.local/bin/z3"
          echo "$HOME/.local/bin" >> "$GITHUB_PATH"

      - name: Typecheck all rule files
        run: |
          for f in $(git ls-files '*.l4'); do
            l4 check "$f"
          done

      - name: Run tests (fail on failed, refused and unevaluable assertions)
        run: |
          status=0
          for f in $(git grep -L -E '^[[:space:]]*ASSUME' -- '*.l4'); do
            if ! out=$(l4 run "$f" 2>&1); then
              echo "::error file=$f::l4 run failed for $f (a type error, a failed assertion, or a directive that could not be evaluated)"
              echo "$out"
              status=1
            elif echo "$out" | grep -q "assertion refused"; then
              echo "::error file=$f::an assertion was refused in $f"
              echo "$out"
              status=1
            fi
          done
          exit $status

      - name: Prove the assertions in files with an ASSUME
        run: |
          status=0
          for f in $(git grep -l -E '^[[:space:]]*ASSUME' -- '*.l4'); do
            l4 prove "$f" || status=1
          done
          exit $status
```

To pin a version, replace the `tag=$(...)` line with `tag=` and a tag from the [releases page](https://github.com/legalese/l4-ide/releases). To build `l4` from source instead, see [Build from source](l4-cli/README.md#build-from-source).

Three details worth knowing:

- `l4 check` exits non-zero on any parse or type error, so the typecheck step needs no extra logic.
- `l4 run` exits non-zero on type errors, on directives that crash during evaluation (an `#ASSERT` whose expression raises is one), and on a failed `#ASSERT`, which prints `assertion failed` and exits 1 while the file still typechecks. It does **not** exit non-zero on a refused assertion: one the rules decline to answer prints `assertion refused` and exits 0. That is why the test step checks two things: the exit code, which catches the type errors, the failed assertions and the ones that could not be evaluated, and a grep for `assertion refused`, which catches the refusals (alternatively, use `l4 run --json` and check that each result of `"kind": "assertion"` has `"value": true`, which a failed assertion, with `false`, and a refused one, with `null`, both break).
- A file with an `ASSUME` line is checked with `l4 prove` instead, because `l4 run` cannot evaluate what reads an input nobody supplied. `l4 prove` decides every `#ASSERT` in the file: one that reads such an input for every value, the others by evaluating them. It exits non-zero when an assertion is refuted or fails, or is still undecided when the solver's time runs out: see [Exit status](l4-cli/prove.md#exit-status). `l4 prove` also proves an `#ASSERT` that reads a section `GIVEN`; the grep above routes only files with an `ASSUME` to it, so extend the pattern if your rules take their inputs in a section `GIVEN`.

If rules use `NOW` or `TODAY`, add `--fixed-now <ISO8601>` to the `l4 run` calls so CI results do not depend on the day the job runs.

---

## Redeploy when a merge changes a live API

If your rules are deployed ([Deploy your rules](../deploying-rules/exporting-rules-for-deployment.md)), merging to main is not the end of the story — the deployment has consumers, and its exported interface is a contract with them.

When you redeploy to an existing deployment name, the interface of the new bundle is diffed against the currently deployed one. **Backwards-compatible** changes go through silently:

- adding a new exported rule
- adding a new _optional_ parameter
- adding a new field to a result

**Breaking** changes are detected and stopped:

- removing or renaming an exported rule
- removing or renaming a parameter, or changing its type
- making a previously optional parameter required
- narrowing the accepted values of an input enum
- changing a rule's return type, removing a result field, or widening an output enum with values consumers may not handle

**Reported, not blocked:** changing the _default_ of an input, which is the value a rule uses when a caller leaves that input out (see [Defaults without `TYPICALLY`](../../reference/types/defaults-without-typically.md)). The update goes through, and the deploy result lists each changed default: the rule, the input, its old value and its new value. An input inside a record is named by its path, such as `cfg.retries`, and one inside a list of records is written with `[]` for the list's elements, such as `jobs[].retries`. Nothing about the shape of the interface changed, but a caller who leaves the input out now gets an answer computed from the new value, so it is worth telling the people who depend on the rule: the report is part of the deploy result, which reaches whoever sent the update, and an answer to a caller carries no notice of it. A changed default does not count as a breaking change, so the breaking component of the version does not move (a deployment version reads `major.breaking.running`, as in `1.0.1`: the last number goes up with every applied deploy, and the middle one only with a deploy that breaks an integration). Adding a default stays compatible and is not reported, and removing one makes the input required, which is breaking. A default is reported only when the old and the new version both publish one.
`TYPICALLY` has been removed, so a new file cannot write a default; see [Defaults without `TYPICALLY`](../../reference/types/defaults-without-typically.md) for what to write instead.

What the report cannot see:

- A default that is not a plain value (a number, a piece of text, `TRUE`, `FALSE`, `NOTHING`, `EMPTY`, which is published as an empty list, or a named choice) is not published, so a change to it is not reported. The same goes for a default written on an `ASSUME`.
- An input whose type changed is reported as a breaking change, and its old and new defaults are not compared. An update rejected for a retyped input therefore lists no changed default for that input, although its default changed too.
- Right after an upgrade, a deployment that the service loaded without compiling it again can report one default that did not change: an older service published a list input's `EMPTY` default as the text "EMPTY", and the same file now publishes `[]`. It goes away once the deployment has been compiled again, which any redeploy does.
- Two numbers that differ only beyond about 16 digits compare as equal.
- A rate or threshold written inside the body of a rule is not a default, so changing it is not reported. The check compares what a rule asks for, and does not compare what it answers.

Both surfaces enforce this. The VS Code Exports tab runs the check client-side and warns you before you confirm ([Update a deployment](../deploying-rules/exporting-rules-for-deployment.md#update-a-deployment)); the service runs the same diff server-side on a guarded update and rejects it outright with a message listing every incompatibility:

```
Update rejected — it would break existing integrations:
  calculate premium parameter applicant.risk score removed;
  qualifies for discount return type changed from BOOLEAN to NUMBER
```

If the break is intentional, overwrite explicitly: confirm the warning in VS Code, or run `l4 redeploy --force`. The deployment's version number records it — the breaking component of the version is bumped, so consumers can see at a glance that the interface changed incompatibly.

While the service keeps running contracts of the deployment, it also refuses an update in which any rule file differs, even by a comment.
`l4 redeploy --apply-to-kept-contracts` applies that one, and every contract is then read under the new rules ([l4 redeploy](l4-cli/redeploy.md#contracts-that-the-service-keeps)).

One case looks like a break and comes from the upgrade, not from your change: right after the service itself is upgraded, a service started with `--lazy-load` (an operator setting that compiles a deployment only when something first asks for it) compares your update with the schema the previous run cached, so an unchanged bundle can be rejected as breaking. [The service documentation](../../../jl4-service/README.md#async-deployupdate-jobs) lists the ways through; one is `l4 redeploy --force`, which the service refuses with `409` while the deployment has instances in its instance ledger.

Practical workflow:

- **Tag what you deploy** (`git tag deployed/insurance-premium/2025-07-01`) so the live interface always corresponds to a known commit.
- **Prefer additive evolution.** Add the new rule or optional parameter alongside the old one; retire the old one in a later, announced release.
- **Treat an intentional break like a major release**: coordinate with consumers first, then overwrite, then note the new deployment version in the PR.

---

## Next steps

- [Test your rules](testing-your-rules.md): the assertions your CI runs.
- [Deploy your rules](../deploying-rules/exporting-rules-for-deployment.md): the deployment this page protects.
- [Using the l4 CLI](l4-cli/README.md): every command used in the workflow.
