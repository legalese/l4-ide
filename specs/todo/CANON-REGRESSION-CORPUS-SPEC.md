# The regression corpus spans two repos: `jl4/examples/legal` and canon's blessed dirs

**Status:** RULED 2026-09-15 (Meng). §3B **BUILT 2026-09-15**; §4's migration **BUILT 2026-09-16**
— see the Built / Not built lists at §3B, and §4's own record of what was actually done.
~~§4's migration is **not** built and nothing is deleted yet.~~ ~~Nothing below changes a workflow,
a test harness or a file under `jl4/examples/` yet.~~ Both sentences were true when written and are
now false: §3B added a CI job, a golden glob and 85 files under `jl4/examples/canon/`; the pin bump
carried the mirror to 90; and §4 deleted 45 files from `jl4/examples/legal/`. The measurements are
from `unstable` `388f8605` and canon `mengwong/drafts` `299dd490`, taken the evening of 2026-09-15.
**§4.2 (LODGER) BUILT 2026-09-23:** the remaining canon-bound subjects moved, the mirror carries
`registers/*.json`, with twelve blessed rows. ~~**The pin is on canon `main`** as of 2026-09-26 (`6b6476d6`).~~ It was a commons BRANCH commit from 2026-11-01 to 2026-12-02, on commons `main` from 2026-12-02 (`5c5fb2f5a`, §4.4), a branch commit again from legalese/l4-ide#1061 (`51f9b4005`, the `us/regcf` re-bless, pinned 2026-12-16), and back on commons `main` from the commit that pins `1beb4111b` (bumped 2026-12-16), then a branch commit again from legalese/l4-ide#1135 (`577ce3437`, the two `us/regcf` goldens re-blessed for the clock line a number trace's residual now prints, pinned 2026-12-20 UTC), and back on commons `main` from `ba08bd246` (the same two lines over commons `92846d3b8`, bumped 2026-12-21 UTC); see M7 and the log in `etc/canon-pin.json`.
**§4.3 DONE 2026-12-02:** `sg/child-support` left the mirror, ruled by Meng, because commons moved it out of its own `main` on 2026-10-19; eleven blessed rows, and §4.3 names the recovery point and the ways back.
**§4.4 DONE 2026-12-02:** the pin caught up to commons `main`; 42 goldens were red against it, 7 stale, 12 missing and 23 stale after commons edited the sources, and none is a compiler behaviour change.

## 1. The ruling, verbatim

> i appreciate that we have been using jl4/examples/legal as a regression corpus; but we should
> write README and memory and other docs or scripts to note that regressions are to run against
> certain blessed dirs of the canon as well as what's in l4-ide; so i believe that if we were to
> refactor that way nothing would be lost, just moved; and there would also be some corpora left
> inside jl4/examples/legal that are not in canon, and that's ok too

and, on the consequence:

> i suppose this will present some challenges to the CI which assumes everything is in one repo.

What it settles: `jl4/examples/legal/` **is** the language's regression corpus and stays one; a
second set of directories in `legalese/canon` — explicitly blessed, not "everything" — joins it;
a subject that is already in canon leaves l4-ide (moved, not lost); subjects that are not in
canon stay where they are.

## 2. What was measured before ruling

- **Only two l4-ide subjects duplicate canon today.** `legal/chubb/chubb.l4` is byte-identical to
  `subjects/us/chubb-hospital-cash/encodings/blind-inert-2026-08/chubb.l4`. `legal/sg-succession/`
  has seven `.l4`; five are the same names as `subjects/sg/succession/encodings/legalese/` and two
  (`sg-succession-cases.l4`, `sg-succession-wizard.l4`) ~~have no canon counterpart~~.
  **Corrected 2026-09-15: true of `sg-succession-wizard.l4` only.** `sg-succession-cases.l4` IS in
  canon, at `.../encodings/legalese/cases/` — byte-identical, and all four of its goldens
  byte-identical too (measured at `9a1a3155`). It was missed for the same reason the count in the
  fourth bullet was: it sits one level down, in `cases/`. The count got corrected and the two
  sentences resting on it did not, which is the drift this document is otherwise about. `regcf`, `bna`,
  `charities-cleanroom` and the seven single-file subjects are not in canon.
- **What hangs off the two:** an `etc/go/subjects/<subject>/subject.json` each, pointing at
  `jl4/examples/legal/...` paths (every registered subject does — `chubb`, `regcf`, `sg-succession`);
  32 goldens between them under the `legal/**` glob (`jl4/tests/Main.hs`); three specs cite
  `sg-succession` files by `path:line` (`SUBJECT-TO-NOTWITHSTANDING-SPEC.md`,
  `NLG-TNR-ROUNDTRIP-SPEC.md`, `SET-OPERATORS-SPEC.md`). The `pr-checks.yml` and
  `etc/check-not-precedence.mjs` mentions are comments. `chubb` has no importers outside its dir.
- **canon is public** (`gh api repos/legalese/canon` → `visibility: public`), so CI can check it
  out at a pinned SHA with no token.
- **canon's encoding dirs already carry the four jl4-test goldens per file** (`tests/<stem>.{golden,
ep.golden,nlg.golden,schema.golden}`) — `sg/child-support/encodings/legalese` ~~5~~ **6** `.l4` / 24
  goldens, `sg/succession/encodings/legalese` ~~5~~ **6** / 24, both chubb encodings 1 / 4 each,
  `sg/penal-code-1871` 1 / 4. `il/ofek-hadash-2008` (~~9~~ **10** `.l4`) and `sg/pdpa-2012` carry none.
  The tenth is `source/_salary-table-tail.l4` — the SAME "missed the one a level down" error, in
  the very bullet that corrects it elsewhere. It is not a module: bare `§§`, no `IMPORT prelude`,
  concatenated by a script beside it. `sync-canon.mjs`'s allowlist excludes it by directory, so
  blessing ofek later will not vendor it.
  **Corrected 2026-09-15 while building §3B:** each of those two dirs keeps a SIXTH `.l4`
  one level down, in `cases/`, which the original count missed. The GOLDEN count was right all
  along — 24 is 6 stems × 4 — so the two halves of that sentence disagreed with each other and
  the `.l4` half was the wrong one. Across the five blessed dirs: **15 `.l4`, 60 goldens**,
  exactly four per file. The miscount is the reason §3B.2's hoist exists at all, so it is
  corrected here rather than quietly fixed.
- **Not every canon dir checks green with today's binary.** With the `unstable` `388f8605` `l4`
  and its embedded prelude, every encoding dir under `subjects/{sg,us,il,contracts,doctrine}`
  passes `l4 check` except `sg/succession/encodings/cleanroom-2026-08`, where `family-cases.l4`
  and `probate-administration-act.l4` exit non-zero on an Info-level diagnostic at
  `daydate.l4:104:8-104:50` — while their canon goldens say `Evaluation successful`. The goldens
  were blessed by an older binary. **This is the drift the ruling is about, observed before the
  mechanism exists**, and it is why §3's list is explicit.
- **Most of canon's content is on a per-person shelf**, `mengwong/drafts` (3572 files, 59 `.l4`),
  not `main` (3319 / 55). A dir blessed at a SHA on a shelf is a dir that can be rebased away.

## 3. The mechanism — two shapes, one chosen

Meng, later the same evening, on the CI cost of the cross-repo shape:

> if it is really unpleasant to have regression CI split across to the canon repo then i'm okay
> with vendoring in

**Chosen: vendoring (§3B), under that conditional.** The GM's assessment of "really unpleasant":
the checkout is one step, but the split makes every output-changing compiler PR re-bless goldens
in a second repo before it can merge (§5), makes every local developer and the go pipeline carry
`L4_CANON_DIR`, and leaves `etc/go` unable to address a subject until it learns `canon:` paths.
Vendoring removes all three at the price of a checked-in mirror — and a mirror with a pin and a
CI equality check is _detected_ duplication, not the silent kind the rest of this document is
about. Meng to confirm on return; recorded here so the two shapes are not re-derived.

### 3A. Cross-repo at a pin (not chosen)

1. **A pin, not a tracking ref.** `etc/canon-pin.json` in l4-ide:
   `{ "repo": "legalese/canon", "sha": "<40 hex>", "blessed": ["subjects/sg/child-support/encodings/legalese", ...] }`.
   CI checks canon out at exactly that SHA. The pin is the contract between the two repos: a
   compiler PR whose output changes bumps it to a canon commit carrying re-blessed goldens (any
   reachable SHA — a canon branch commit is fine, since the repo is public); a canon change that
   the compiler no longer accepts arrives in l4-ide as a pin-bump PR and is reviewed as one.
2. **One golden harness, not two.** `jl4-test` (`jl4/tests/Main.hs`) reads the pin and, when
   `L4_CANON_DIR` is set, adds each blessed dir to the golden globs with today's semantics
   (`failFirstTime = True`, four goldens per file; ~~`--accept` to bless~~ **blessing is
   delete-the-golden-and-run-twice — see §3B's review note**). Locally, `L4_CANON_DIR`
   unset → the canon block is skipped with a printed notice, exactly as `etc/validate-dmn.mjs`
   skips without dmnmd. In CI it is never unset.
3. **A CI job, `Canon Corpus`,** in `pr-checks.yml`: `actions/checkout` with
   `repository: legalese/canon`, `ref: ${{ pin.sha }}`, `path: canon`; then the golden suite with
   `L4_CANON_DIR=$GITHUB_WORKSPACE/canon`. Runs whenever `jl4-core/`, `jl4/`, `l4-cli/` or the pin
   changes; reuses the warm-start build artifact the Haskell job already produces. Required in the
   merge-queue ruleset once R1 (issue #394) has shown that adding a required check is a thing that
   happens.
4. **Blessed is explicit and lives on canon `main`.** The list is edited by PR in l4-ide; a dir is
   eligible once it (a) is on canon `main`, (b) carries goldens, (c) checks green at the pin. §2's
   measurement gives the first list: `sg/child-support/encodings/legalese`,
   `sg/succession/encodings/legalese`, `sg/penal-code-1871/encodings/legalese`, both chubb
   encodings. Not `cleanroom-2026-08` until its goldens are re-blessed; not `ofek-hadash-2008` or
   `pdpa-2012` until they have goldens.
5. **`etc/go` learns `L4_CANON_DIR`.** A `subject.json` may point at `canon:subjects/...`; the
   driver resolves it against the checkout. Until then a canon-hosted subject cannot be run by the
   pipeline, which is the open question the programme board carries under "Branches".

### 3B. Vendored at a pin (chosen)

**Built 2026-09-15**, on `mengwong/canon-vendor`, cut from `unstable` `388f8605`. What follows
replaces this section's earlier "proposed" standing; the numbered design below is unchanged and is
what was implemented, with the two departures named under _What review changed_.

**Built:**

- **`etc/canon-pin.json`** — repo, 40-hex SHA, and the five blessed dirs as `{from, to}`. It also
  carries, in its own header, why each _unblessed_ dir is unblessed, so the next person does not
  re-derive it.
- **`etc/sync-canon.mjs`** — `--pull` (shallow-fetches canon at the pin into a temp dir and
  rewrites the mirror), `--check` (tree diff, what CI runs), `--bump <sha>`, `--selftest`
  (16 cases: hoist, collision refusal, allowlist, the three mutations — hand-edited mirror, pin
  moved without pull, stale canon golden — plus a blessed dir absent at the pin and a malformed
  pin).
- **`jl4/examples/canon/`** — 85 files: 15 `.l4`, 60 goldens, 5 `encoding.json`, 5
  `SOURCE-LICENSE.md`. Plus a `README.md` of this repo's own, exempt from `--check` by name.
- **The golden glob.** `canon/**` joins `legal/**` in `jl4/tests/Main.hs` and
  `etc/check-corpus-goldens.mjs`, which CLAUDE.md §3.1 requires to stay in step. Measured after:
  `check-corpus-goldens` reports **470 corpus files, each with all four goldens**.
- **`canon/**`joins the`prettyLayout` round-trip too\*\* (§3B.2 did not say either way; GM's view
  and this implementation's). The block's own comment defines its corpus as "exactly the files the
  'ok files' block typechecks", so excluding canon would have falsified that sentence.
- **One CI job, `Canon Mirror`** — `--selftest` then `--check`, no path filter and no build,
  because what it checks is whether the mirror still equals canon at the pin, which no `paths:`
  filter can predict.
- **Docs**: `jl4/examples/canon/README.md`, a new `jl4/examples/legal/README.md` stating the split,
  and CLAUDE.md §3.1's glob list.

**Not built, and each is a place this document still describes more than the tree does:**

- **`--push-goldens`** (§3B.3). The mirror reads canon's goldens and never writes them back, so
  re-blessing after an output change is a canon-side edit plus a pin bump. The consequence is
  handled rather than hidden: `--check` reports a differing golden **separately and non-fatally**,
  because making it fatal would reintroduce exactly the cross-repo blessing deadlock §5 says
  vendoring was chosen to avoid. §6's open question — whether canon or l4-ide owns the goldens —
  is therefore still open, and this implementation assumes canon owns them.
- **The migration (§4).** ~~Nothing is deleted: `legal/chubb` and `legal/sg-succession` still
  exist and are still globbed, so those two subjects are duplicated _within this repository_ until
  §4 runs. That is deliberate — ship the mechanism, see it green, then move.~~ **Superseded
  2026-09-16 — §4 ran.** 45 files were deleted and the duplication is gone. Both directories do
  still exist, but hold only what the mirror does not carry: chubb's source deposit, and
  sg-succession's deposits, `app/` and `cleanroom-2026-08/`. `legal/chubb` now contains no `.l4`
  at all, so the `legal/**` glob yields nothing from it.
- **The merge-queue requirement.** `Canon Mirror` is not a required check in the ruleset.
- **The pin is on canon `main`**, as §3A.4 and §3B.6 require. ~~It has been there since 2026-09-26 (`6b6476d6`, `"ref": "main"` in `etc/canon-pin.json`).~~ That was false from 2026-11-01 to 2026-12-02, when the pin was a commons BRANCH commit; it is true again as of 2026-12-02 (§4.4). Canon#2 moved the drafts shelf onto `main` on 2026-09-26, and `--check` confirmed every blessed `from` directory was byte-identical at both SHAs.

**What review changed** (two read-only adversarial refuters, plus GM's own reading):

- **The wrinkle was real and the reason for it was not.** Two blessed dirs keep a cases file at
  `cases/x.l4` with its goldens in the dir-level `tests/`. The obvious diagnosis — that a nested
  file cannot resolve its sibling imports — is **false**: measured at the pin, both layouts pass
  `l4 check`. The hoist is needed for **goldens only**, because
  `takeDirectory inputFile </> "tests"` would look in `cases/tests/`, and canon has no
  `cases/tests/` directory anywhere. Had the change shipped on the import rationale it would have
  been right for the wrong reason and the next person would have re-derived it wrongly.
- **`--accept` never existed, and this document is where it came from.** §3A.2 above said the
  golden harness takes "`--accept` to bless". It does not — measured:

  ```
  $ cabal test jl4-test --test-options='--accept --match "canon/sg/penal"'
  jl4-test: unrecognized option `--accept'
  ```

  The sentence entered the tree in this spec's own first commit (`9853462d`, merged via #396) and
  was then copied, unchecked, into `jl4/tests/Main.hs`, `jl4/examples/canon/README.md` and
  **`CLAUDE.md`** — where it was sharpened into "do not bless its goldens with `--accept`", an
  instruction not to use a flag that does not exist, which implies that it does. That is the
  borrowed-claim rule failing twice over: once where the claim was written, once at each site that
  repeated it without running it.

  The real mechanism is the one CLAUDE.md §3.1 already taught: delete the stale `.golden` and run
  `cabal test jl4-test` twice — once to write it and fail, once to prove it holds. It cost a wrong
  reading before it was caught: an "accept" run reported `FAIL` and was read as a test failure when
  it was the unrecognized-option error, and the goldens that appeared came from the _next_ run's
  `failFirstTime` rather than from any blessing.

- **The first run found a stale canon golden, which is what the mechanism is for.**
  `sg-csp.golden` carried two lines; today's binary adds a 19-line Info block at `sg-csp.l4:79:8`
  telling the author that `ASSUME` is being retired in favour of a section-level `GIVEN`. The
  **binary is right and the golden is stale** — that diagnostic is landed behaviour (the
  ASSUME-as-implicit-parameter arc), and l4-ide's own corpus was swept for it in #337 while
  canon's was not. It was re-blessed in canon and the pin bumped, exercising the §5 loop on a
  real divergence rather than a constructed one. Note what did **not** happen: the mirror was not
  re-blessed in place, which would have made this repository's copy disagree with canon silently.
- **`--check` counted build output as a difference.** `jl4-test` writes a gitignored
  `<stem>.actual` beside every golden; the raw directory walk called all sixty of them EXTRA and
  failed. It fires only for someone who has just run the tests and never in CI, so the person who
  meets it is the one least able to believe it. `--check` now filters through `git check-ignore`.
- **§2's count and §4's paths were both wrong** and are corrected in place above rather than
  silently — see the two _Corrected 2026-09-15_ notes.

1. **The same pin.** `etc/canon-pin.json`: `{ "repo": "legalese/canon", "sha": "<40 hex>",
"blessed": [ { "from": "subjects/sg/child-support/encodings/legalese", "to": "sg/child-support" }, ... ] }`.
2. **A mirror in the tree.** `jl4/examples/canon/<to>/` holds a verbatim copy of each blessed dir
   at the pin — `.l4`, `tests/` goldens, `encoding.json`, `SOURCE-LICENSE.md`; not `source/raw`,
   not `report/`, not `app/`. `jl4/examples/canon/README.md` says: **do not edit here; edit in
   canon and bump the pin.** The `legal/**` golden glob gains a sibling `canon/**`
   (`jl4/tests/Main.hs`, `etc/check-corpus-goldens.mjs`), with today's semantics unchanged.
3. **`etc/sync-canon.mjs`** does the copying: `--pull` fetches canon at the pin (public repo,
   `git archive` or a shallow clone into a temp dir) and rewrites the mirror; `--check` diffs the
   mirror against the pin and exits non-zero on any difference, naming the files; `--bump <sha>`
   updates the pin and pulls. Goldens are the one exception to "verbatim": the mirror's goldens
   are re-blessed in l4-ide when the compiler's output changes, and `--push-goldens` writes them
   back to a canon branch so canon's copy can catch up by its own PR. Canon's goldens being stale
   is then visible (`--check` reports it) rather than fatal.
4. **One CI job, `Canon Mirror`,** runs `etc/sync-canon.mjs --check` on every PR (no build
   needed — it is a tree diff against a public repo at a SHA) and fails when the mirror has been
   hand-edited or the pin moved without a pull. The regression itself runs in the existing
   Haskell job, because `canon/**` is just another golden glob. Nothing in CI reaches across a
   repo boundary except this one equality check.
5. **`etc/go` is unchanged.** A vendored subject is at an l4-ide path; `subject.json` points at
   `jl4/examples/canon/<to>/...`. The open question about `canon:` addressing closes.
6. **Blessed is explicit and lives on canon `main`** — §3A.4's _location_ requirement applies
   unchanged, and so does the first list. **Its eligibility test does not.** §3A.4 said a dir is
   eligible once it "checks green at the pin", which was written before there was a harness to ask.

   **RULED 2026-09-15, replacing that clause: a directory is blessed when its four goldens per
   file match the pinned binary's output UNDER THE HARNESS.** `l4 check` exiting zero is
   necessary and **not sufficient** — it is a weaker question, and the first run showed the two
   answers diverge. `canon/sg/child-support/sg-csp.l4` passes `l4 check` (0 of 15 mirrored files
   exit non-zero) and **fails** the harness (1 of 90 examples), because the binary emits an
   Info-level ASSUME-retirement diagnostic that canon's golden predates. The harness is the
   definition of green, because the harness is what CI runs.

## 4. The migration — DONE 2026-09-16

**Built**, on `mengwong/canon-migrate`, after §3B merged as #398. The plan below is
kept for the record; three of its steps turned out to rest on a false premise, and
what was actually done differs. Read this block first.

**The premise that failed: "the mirror carries every file." It does not**, in two
independent ways, both measured before anything was deleted:

1. **`legal/sg-succession/cleanroom-2026-08/`** — 6 `.l4`, 24 goldens — is the
   encoding the pin deliberately does **not** bless, so **the mirror carries none
   of it**. Deleting the parent directory would have dropped six corpus files and
   their goldens from the regression suite with nothing to replace them. That is
   the whole reason it stayed, and it stands on its own.

   ~~**l4-ide's copy is the healthy one.**~~ **Retracted 2026-09-16 — that was
   unsupported, and it was the load-bearing sentence.** Measured against
   `canon@5f248326`: the two copies' goldens are byte-identical except for one
   column count in `intestate-succession-act.golden` (162 → 158, an identifier
   shortened by the clitic sweep), so l4-ide's copy carries exactly the same
   claim-of-success canon's does. §2 records that the diagnostic which makes
   `family-cases.l4` and `probate-administration-act.l4` exit non-zero is
   **Info-level and sits at `daydate.l4:104`** — a library neither copy owns — and
   that both sets of goldens were blessed by an older binary. The only real
   difference is the sweep: this copy is partly swept, canon's is not, and
   `check-clitic-verbs` still finds six identifiers here. Less dirty is not
   healthy. Re-blessing remains a canon-side job.

2. **The mirror carries no deposit data.** The allowlist takes `.l4`,
   `tests/*.golden`, `encoding.json`, `SOURCE-LICENSE.md` — not `registers/`. Both
   go sidecars name four deposit JSONs each that have nowhere to go.

**What was done instead (ruled by GM, 2026-09-16): delete only what the mirror
carries.**

- `legal/chubb/{chubb.l4, tests/}` and `denovo/{chubb-denovo.l4, tests/}` deleted;
  `denovo/*.json`, `denovo/source/` kept.
- `legal/sg-succession/`'s 7 top-level `.l4` and `tests/` (28 goldens) deleted;
  `cleanroom-2026-08/`, `app/`, `denovo/`, `source/` kept.
- **45 files deleted, none lost** — every one is in the mirror.
- `etc/go/subjects/{chubb,sg-succession}` had **only their corpus-module paths**
  retargeted (5 files: both `subject.json`, both `pins.json`, one
  `known-defects.json`). Deposit paths untouched. All three subjects resolve;
  `etc/go/selftest.mjs` passes — run explicitly, because `verify-branch.sh` does
  not cover it and says so in its own footer.
- Three spec citations retargeted with **line numbers re-verified in the mirror,
  not carried over** (`SET-OPERATORS` §, `SUBJECT-TO-NOTWITHSTANDING`,
  `NLG-TNR-ROUNDTRIP`). The `cleanroom-2026-08` citations in the first two were
  left alone — that directory did not move.
- `jl4/examples/legal/README.md` states the split, including why the two things
  that stayed, stayed.

**Still open, boarded rather than decided here:** whether `registers/*.json` join
the mirror allowlist — which is really the question of how `etc/go` addresses a
canon-hosted subject — and re-blessing canon's `cleanroom-2026-08` from l4-ide's
healthy copy, which is "moved, not lost" running in the other direction.
**Both ANSWERED 2026-09-23, see §4.2:** registers join (M1), and canon's cleanroom copy was
replaced with l4-ide's and blessed.

### 4.1 The plan as written before any of it was measured

- `legal/chubb` → deleted; its mirror is ~~`canon/us/chubb-hospital-cash/blind-inert-2026-08/`~~
  **`jl4/examples/canon/us/chubb-hospital-cash/blind-inert/`**. `etc/go/subjects/chubb` → that path.
  **Corrected 2026-09-15:** this section was written before the blessed list was confirmed, and
  names a path the pin does not produce. The `to` values in `etc/canon-pin.json` are the
  confirmed ones and drop the date suffix — `blind-inert`, `blind-guarded`, `sg/child-support`,
  `sg/succession`, `sg/penal-code-1871`. Said here rather than silently rewritten, because a
  migration section that quietly agrees with the code teaches nobody which one moved.
- `legal/sg-succession` → ~~`sg-succession-cases.l4` and~~ `sg-succession-wizard.l4` lands in canon's
  `sg/succession/encodings/legalese/` first (with goldens, same commit); then the dir is deleted;
  **Corrected 2026-09-15: `sg-succession-cases.l4` is ALREADY there**, with its four goldens, all
  byte-identical to l4-ide's copies. Only the wizard has to move.
  `etc/go/subjects/sg-succession` → the mirror path; the three spec citations retarget to the
  mirror paths.
- `jl4/examples/legal/README.md` states the split: what is here and why, what is in canon and
  where the pin is. `CLAUDE.md` §3.1's "which globs, exactly" gains the canon block. The memory
  note `canon-is-the-home-for-encodings` gains the same sentence.
- ~~Nothing else moves. `regcf`, `bna`, `charities-cleanroom` and the single-file subjects stay in
  l4-ide until they are in canon, and that is fine — the ruling says so.~~ **Superseded
  2026-09-23 by LODGER (§4.2):** all but the single-file subjects moved.

### 4.2 LODGER — the rest of the canon-bound corpus moves, DONE 2026-09-23

**The ruling.**
Meng ruled LODGER on 2026-09-23, and the action as ruled was:

> Do the move on `unstable` as its own PR, the way succession moved: the subjects go to canon, `unstable` vendors them back under `jl4/examples/canon/`, and the readers are re-pointed there.

The subjects were `regcf`, `bna`, `charities-cleanroom`, whatever was left of `sg-succession` (`app/`, `cleanroom-2026-08/`, `denovo/`, `source/`), and `miles-card`.
SUITCASE, also 2026-09-23, fired it with rulings on the plan's open points:

- **M1: the mirror carries `registers/*.json`.** This answers §4's boarded question.
- **M2: source texts stay in l4-ide.** That covers the Singapore Acts, the card issuers' terms, and `miles-card/source/`.
  SUPERSEDED 2026-10-01 — for the card issuers' terms by UNDERWEAR, for the Singapore Acts by HEIRLOOM. Meng ruled that an openly published document is cited by its authoritative URL and `sha256` and fetched from its publisher, not redistributed, and that a public repository does not point into a private one. `miles-card/source/` left the tree; legalese/canon#5 pins the documents by URL and digest and adds the row's `source/fetch.sh`. HEIRLOOM did the same for `sg-succession/source/` and `sg-succession/cleanroom-2026-08/source/`: the succession rows' bundles drop their `local_path`s, and their existing `source/fetch-sso.py` re-creates every PDF and rendering byte-identical to what left (checked 2026-10-01). M2 now describes nothing in this tree.
- **M3: Reg CF keeps `README.md`, `PROJECTIONS.md` and `figures/` in l4-ide.** Canon gets its own `NOTES.md`.
- **M4: the explainer's README citations stay on the l4-ide copy.** This follows from M3.
- **M5: deposit Jersey's `SOURCE-EXTRACT.md`.** Meng: "you can find the jersey charities act online, it's public law."
- **M6: SUITCASE is the HG2 go** to publish these subjects in public canon.
- **M7: the pin stays on a `mengwong/drafts` SHA.** SUPERSEDED 2026-09-26. That day Meng ruled that canon deposits go to `main` (legalese/l4-ide#497), and canon#2 moved the shelf onto `main`. The pin was re-referenced to `main` `6b6476d6` in the SPACEBAR/ALMANAC re-bless.

**What was done — canon** (drafts `7a87b244` → `9ef88a7a`, merge of `claude/lodger-deposit`):

| canon commit | what                                                                                                                                             |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| `08608fb`    | `us/regcf`, new. Rows `legalese` and `cleanroom-2026-08`, with `source/` at the subject level (US federal text, public domain, 17 U.S.C. § 105). |
| `728c04b`    | `uk/bna-1981`, new, OGL v3.0.                                                                                                                    |
| `224d618`    | `je/charities-2014`, new, OSAL-J v1.0, kept in its original layout.                                                                              |
| `8c720aa`    | `sg/succession` `cleanroom-2026-08` refreshed from l4-ide's copy.                                                                                |
| `99cb764`    | `contracts/payments/sg-miles-card`: 3 NLG goldens refreshed, the source bundle merged, 3 files added.                                            |
| `ea72ecb`    | three surface-map module paths re-pointed at this repository's mirror                                                                            |

Every moved file went into canon **byte-identical** to l4-ide `7df7a3ca6`, checked by git blob id per file.
There are two exceptions, both named in their commits: the miles-card source bundle is a merge of two diverged copies, and `ea72ecb` changes three surface-map paths.
The Jersey terms turned out to be **determined**, which the plan had said they were not.
jerseylaw.je's Copyright page offers the legislation under the Open States Assembly Licence – Jersey v1.0.
That page, and the licence itself (read from an Internet Archive capture, because statesassembly.je answered 403), are quoted and dated in the row's `SOURCE-LICENSE.md`.

**What was done — here:**

1. `sync-canon.mjs`'s `included()` admits `registers/<name>.json`, one level deep, with a selftest case.
   A positive control showed the new case fails when the line is disabled.
   `--pull` at the old pin vendored the 9 registers of rows that were already blessed.
2. The pin moved to `9ef88a7a`, and six rows were blessed: `sg/succession/cleanroom`, `us/regcf/cleanroom`, `us/regcf`, `uk/bna-1981`, `je/charities-2014` and `contracts/payments/sg-miles-card`.
   Each subject's primary row is listed **last**, because `check-canon-citations.mjs` maps a subject to its last blessed row.
3. 198 files were deleted from `legal/`, and every functional reader was re-pointed in the same commit: the DMN and BPMN tests, the CI `dmn:` filter, three go sidecars, the Reg CF explainer, the go selftest and a fixture, `ladder-svg`'s test and demo, the `regcf-wizard` nix bundle, and `m3-baseline-check.py`.
4. Prose locators were re-pointed: the skill's `source-patterns/`, `doc/`, READMEs and comments. Records were left alone, per `b7eb2ecce`'s rule.

**What stayed in `legal/`, and why:** `jl4/examples/legal/README.md` lists each item and the reason for it.

**Measured after:**

- The 25 modules and 100 goldens under `canon/` are the same bytes that `legal/**` had defended.
- `sync-canon --check`: the mirror matches `9ef88a7a`.
- `check-corpus-goldens`: 533 files, the same total as before.
- The narrative citation step: 96 checked, 0 unresolved.
- `node etc/go/selftest.mjs` with a worktree `l4`: all checks pass, with 1 skip (`--with-driver` only).
- `go.sh plan` passes for every subject and encoding.
- Every sidecar path exists except `sg-miles-card`'s `comparison.surface_map`, which was declared before it existed on `unstable` too.

**What review changed:**

- **Canon's cleanroom was not failing for the reason the pin said.**
  The pin blamed an Info diagnostic at `daydate.l4:104`.
  Canon's copy failed `l4 check` on a NOT-precedence **error** at `probate-administration-act.l4:1915:23`, which l4-ide had fixed in `106114777` and never carried over.
  The pin's comment now says so.
- **A reader the plan called silent was loud.**
  `fixtures/source-bundle.valid.json` names `bna/source-s1.txt` as its assembled artifact.
  With that file gone, four go-selftest assertions failed.
  The fixture now carries its own byte-identical copy, and its `sha256` matches the recorded digest.

**Not done here, deliberately:**

- **`jl4/tests-cli/Main.hs:1167-1170` and `:5313` still name the old `legal/` paths.**
  FILLET (#478) is moving those lines into per-backend modules.
  Whichever lands second re-points the five string literals.
  Until then, the `l4-cli-test` cases that read them fail on this branch.
- **`ofek`'s sidecar still declares no `natlang_sources` or `comparison`.**
  Its registers are vendored now, but declaring them changes what a run of that subject measures, which is its own change.
- **Reg CF's `source/` is not vendored.**
  So `register-validate`'s digest checks over the Reg CF cleanroom bundle report _skip_ in this repository.
  They pass in canon, where the bytes are.

### 4.3 `sg/child-support` leaves the mirror — RULED by Meng 2026-12-02, DONE the same day

**Ruling (Meng, typed in the GM session on 2026-12-02 and relayed by GM; each sentence verbatim):**

> i think, let's remove the child-support stuff from l4-ide. i'll ask him what was behind the decision and we can put it back.

> i don't think the 24 goldens will be a great loss

> if we need to put it back we can vendor it from solutions

**What forced it.**
Commons commit `699efaaff` (2026-10-19, "sg: keep only baseline encodings in commons; move 27 others to legalese/solutions (Litigate.4/sg)") moved the encoding out of commons `main`.
On commons `main` today `subjects/sg/child-support/` holds `subject.json` and no `encodings/` directory, so no pin on `main` can hold the mirror's `sg/child-support`, and `etc/sync-canon.mjs --bump` to a `main` commit refuses with "blessed directory is not present at the pin".
The commit's own message says the encodings moved "unchanged"; this spec did not compare them.

**What was done.**
One commit, made against the old pin `2ae4fee7d` so the mirror stays self-consistent (`node etc/sync-canon.mjs --check` read "mirror matches legalese/commons@2ae4fee7de47" after it, 2026-12-02):
the `sg/child-support` entry is dropped from `blessed` in `etc/canon-pin.json`, which now has eleven rows where it had twelve, and the 35 tracked files under `jl4/examples/canon/sg/child-support/` are deleted (6 sources, 24 goldens, `encoding.json`, `SOURCE-LICENSE.md` and three registers).
Nothing else in the mirror moved.

**The condition.**
Meng is asking the author of `699efaaff` why the encoding left commons on 2026-10-19, and it may be put back.
That reason is not known to this spec, and nothing here says the removal is permanent.

**The recovery point is `legalese/commons` commit `ba32c99b83f9ad5bfa523a1c8f85ee08728ea08a`, the parent of `699efaaff`.**
It is on commons `main`'s history, and `subjects/sg/child-support/encodings/legalese` holds 16 entries there (checked 2026-12-02).
It gives the PRE-move state, which differs from what the mirror held at `2ae4fee7d` in one file, `tests/sg-child-support-cases.nlg.golden`, re-blessed on the pin's branch (`git diff ba32c99b8 2ae4fee7d -- subjects/sg/child-support/encodings/legalese`, checked 2026-12-02).

**Putting it back is NOT a plain revert of the removal commit.**
Reverting the commit would restore the 35 files and the blessed row, but the row would point at a path that is not on any commons `main` commit, and a pin on `main` could not satisfy it.
There are three ways back; Meng named the first:

1. **Vendor it from `legalese/solutions`** (`Litigate.4/sg/child-support/legalese`), which is Meng's route ("if we need to put it back we can vendor it from solutions").
   That gives the CURRENT state of the encoding, not the pre-move one, and its goldens are blessed in this tree by the ordinary procedure, as `jl4/examples/legal/` is.
   It would be a vendored copy, not a mirror: there is no pin to check it against.
2. **Take it from `ba32c99b8`** in commons: the pre-move state, as a frozen in-tree copy, with the same consequence.
3. **Commons returns the encoding to its own `main`.** Then the blessed row is re-added and the mirror follows the pin as before.

**The restore itself is a separate decision with Meng's word at that time, after he has heard the reason for the move, because the first route puts the content of a private repository into a public one.**

**What else changed in this commit (each citation of a file that left, or a count it made stale).**
`IMPLICIT-PROPS-DESIGN.md`, `PATTERN-REFERENCE-RULE-SPEC.md`, `TYPICALLY-ONE-BEHAVIOUR-SPEC.md`, `RELATIVE-IMPORTS-SPEC.md` and `etc/apply-clitic-sweep.mjs` each gain one dated line naming the recovery point where they cite `sg-csp.l4`, `sg-childcare-leave.l4`, `sg-child-support-domain.l4` or the child-support registers.
Their original sentences are measurements of the day they were written and are left as written.

### 4.4 The pin catches up to commons `main` — DONE 2026-12-02

**What it was.**
The pin was a commons BRANCH commit from 2026-11-01 (the second branch pin, in `etc/canon-pin.json`'s history) to 2026-12-02, and commons `main` was 2,914 commits ahead of it.
`etc/canon-pin.json` had said "catching the mirror up to main is a separate job, NOT done here" since 2026-11-01.

**What the catch-up measured.**
`jl4-test` against the mirror at commons `main` (`e98a80e7e`), with `unstable` `ff8a24b01` as the compiler (it includes l4-ide#910): 5502 examples and 42 failures, in 42 golden files of 21 sources, none in `sg/child-support` (removed, §4.3).
None is a compiler behaviour change and none is unexplained: in none of them does a type-check, an evaluation or an assertion fail, and the satisfied-assertion counts are unchanged in all six parse-and-check goldens of group C (352, 404, 381, 429, 341, 79).

| group | goldens | what it is                                                     | cause                                                                                                 |
| ----- | ------- | -------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| A     | 7       | commons `main` lacks re-blesses the old pin carried            | `e1b7780e1` (l4-ide #802), `50d3655e6` (#803), `96b2b09a8` (#804), `20d325ff7` (smucclaw/l4-ide#1097) |
| B     | 12      | three sources on commons `main` with no goldens at all         | `6371fbd2f` (2026-10-19, the penal-code seat layer) and `6f3153f94` (2026-10-21, `ymd-shim.l4`)       |
| C     | 23      | `sg/succession` goldens stale after commons edited the sources | `6f3153f94` (2026-10-21) and `6479e7db2` (2026-11-02, commons#29, `YMD` renamed to `YearMonthDay`)    |

**Group A** is the nlg goldens of `sg-miles-card` `citi-rewards`, `il/ofek-hadash-2008` `ofek-cases`, `ofek-placement`, `ofek-salary-table` and `ofek-worktime`, and `us/regcf` `regcf-wizard`, plus the parse-and-check golden of `regcf-denovo` (18 new "I found a problem" warnings, nothing else changed).
`b38cd5ab` is in the chain for `ofek-cases`.
The compiler's output equals the old pin's golden byte for byte, in all 7.

**Group B**: all three sources parse and type-check; `penal-code-cases-seat` evaluates with 39 assertions satisfied and its 39 position blocks are its 39 `#ASSERT` lines; `penal-code-seat` and `ymd-shim` hold no assertions and no `@export`, so their nlg goldens are empty and their schemas read `No @export annotations found in file`.

**Group C**, by an independent review over all 5152 changed lines: 1030 are `YMD` becoming `YearMonthDay` (`6479e7db2`); 268 (134 pairs) are a date literal that printed as `26 June 1992` now printing as a call; 3756 are line numbers and end columns in the parse-and-check goldens; **80 are source edits made by `6f3153f94` and never blessed**; and 18 are git-alignment artefacts.
The 80 are 60 lines for 30 negations that gained parentheses (`NOT x` is now `(NOT x)`: `family-cases` 3, `guardianship-of-infants-act` 1, `intestate-succession-act` 7, `probate-administration-act` 9, `wills-act` 10), 15 lines in `sg-succession-domain.l4` (an inline definition of the date shim, two `TYPICALLY TRUE` defaults commented out, and a "Returned to Commons 2026-10-21" comment) and the 5 added `IMPORT ymd-shim` lines, one in each of the five Acts.
Each of the five Acts has that import at `6f3153f94` (the commit that returned the Acts to commons) and none at `699efaaff~1` (the last commit before they left, where all five Acts exist), and `6479e7db2` adds none (checked in commons 2026-12-02 with `git show <rev>:<path>`), so the first version of this section, which put the 5 lines under `6479e7db2` and counted 75, was wrong; found by the independent review of #912.
Who made what, checked in commons on 2026-12-02: `6f3153f94`, `6371fbd2f` and `699efaaff` are by one author outside the Commons session (co-author line Claude Opus 5.5, no `Claude-Session` trailer), so the never-blessed lines are theirs; `6479e7db2`, the rename, carries the Commons session's own `Claude-Session` trailer.
The author's comment says no answer changes, and the reviewer measured on the base sources that both constructions of `Interpretation` set both fields explicitly; nobody ran the old defaults against the new ones.

**What was done.**
**Commit C is also decided by Claude 2026-12-02, pending Meng's review**, as B is: it blesses goldens for sources written by others that carry 80 lines nobody had blessed, two commented-out `TYPICALLY TRUE` defaults among them, and 134 NLG lines that read worse than before.
Its commons commit message names the unblessed lines and carries no label, and a commit already on commons `main` is not amended, so the label is here and in the PR body.
Commons `main` gained three commits on 2026-12-02, no force, in one push: `88aec4e30` (A), `3f6b15e29` (C) and `88cc8aab9` (B, labelled "decided by Claude 2026-12-02, pending Meng's review: blessed goldens for sources written by others, from the output of unstable ff8a24b01"; it reverts alone).
The first pin of the catch-up was `88cc8aab9`; the review below moved it to `5c5fb2f5a`, recorded `--ref main`, and `jl4-test` on its mirror reads 5460 examples and 0 failures (run while the pin named the port's first branch commit; the 331 mirror files are the same blobs at `5c5fb2f5a`).

**What the first version of this catch-up missed.**
The independent review of #912 found that pinning `88cc8aab9` reverted three comment-only edits to `theft-378-379.l4`, `cbt-407-409.l4` and `robbery-390-392.l4` and to their three exactprint goldens, which the l4-ide mirror had carried since 2026-11-26 from the branch the pin then named.
They had never been put on commons `main`; the NOTES line beside them had not either.
Both were ported to commons `main` as `69f64b0ba` and `5c5fb2f5a`, and the pin moved to the second.
The port leaves out two things on purpose: the `subjects/README.md` sentence, which `main` already has, and two sentences in `notes/forks.md` that point at `legalese-whole-code`'s forks P-22 and P-23, which exist on `main` although the side branch's parent lacked them.
An independent review of the port found its source edits comment-only (stripped of comments the three files equal `main`'s, `l4 check` and `l4 run` agree on all 14 modules of the directory with 303 assertions satisfied, `l4 nlg` is identical) and found that last point.
With the port the mirror differs from #911's first head in 56 files, 18 changed and 3 added sources and 23 changed and 12 added goldens, where the first pin had 62; against `ae1996904` it differs in 91 files (15 added, 35 deleted and 41 changed), because #911's 35 removals come on top.
A fresh reviewer that had not seen this classification found A 7 of 7 blob-identical to the old pin, found no error recorded in any B golden, and classified C as above.

**Information, not a defect of ours.**
L4's NLG prints a calendar date only when the callee comes from `daydate.l4` or is `DATE_FROM_DMY` (`jl4-core/src/L4/Nlg.hs`, `daydateLiteral`: "a user's own YMD is not touched"), and commons' shim is neither, so group C records `` `YearMonthDay` with 1992, 6 and 26 `` where the old goldens read `26 June 1992`.
The shim is also defined twice: inline in `sg-succession-domain.l4` and in `ymd-shim.l4`.

**For Meng: `YMD` becoming `YearMonthDay` is a change of constructor, not only a rename.**
Before commons `6f3153f94`, `sg/succession` used `daydate`'s `YMD`, the STRICT constructor, which refuses an out-of-range month or day (`jl4-core/libraries/daydate.l4:111-130`: `YMD 2026 28 7`, a transposition, and `YMD 2023 2 29` are refused).
The shim `YearMonthDay y m d MEANS Date d m y` is the LENIENT `Date d m y`, which rolls an out-of-range component forward, so a bad date literal in `sg/succession` would now be accepted silently.
Lines naming `YMD` in the mirror's `.l4` files fell from 913 at `ae1996904` to 374 at this pin (`git grep -w -c YMD <rev> -- 'jl4/examples/canon/*.l4'`; `sg/succession` 518 to 7, the 7 being comment lines, and `sg/child-support`'s 28 left in #911), and 517 lines of `sg/succession` now name `YearMonthDay`.
The satisfied-assertion counts are equal, so no literal in the corpus is known to be out of range today; what is gone is the check on the next one.

**Where commons `main`'s version wins in the mirror**, by commit: `73726481a` (`sg-miles-card`, 2 files), `6371fbd2f` and `6f3153f94` (`sg/penal-code-1871`, 3 non-golden files: `encoding.json` and the two seat sources), `6f3153f94`, `6479e7db2`, `91e7c26a6` and `443329724` (`sg/succession`, 16 non-golden files) and `699efaaff`, the move whose files `6f3153f94` brought back.
`sg/child-support` is the one place `main` has nothing to offer, §4.3.

## 5. The CI challenge the cross-repo shape has, stated plainly (why §3B was chosen)

Two repos means two blessing cadences, and a required cross-repo check can deadlock: the compiler
PR needs canon goldens re-blessed by the new binary, and canon cannot bless with a binary that has
not merged. The pin breaks the cycle — the compiler PR author builds the binary, re-blesses on a
canon branch, pushes that branch, and points the pin at its SHA; the canon PR merges after. It is
one extra step per output-changing compiler PR, and it is the step that today is silently skipped
(§2's `daydate.l4:104` finding is what skipping it looks like). The alternative — tracking canon
`main` — makes every l4-ide PR's CI depend on what someone merged to canon that morning, which is
the one-repo assumption in a worse form.

**How a branch pin ends (decided by Claude 2026-12-02, GM's condition, pending Meng's review).**
The branch pin above stays allowed; this adds a way to see one that has lingered and a way to end it.
`etc/sync-canon.mjs --check` and `--bump` print one NOTE line, and still exit 0, when the pinned commit is not an ancestor of its repository's `main`, and `--check` writes the same line to the `Canon Mirror` job summary.
The reason is that a commit that lives only on a branch is lost when the branch is deleted or force-pushed, after which `--check` fails on every PR for a reason none of them caused.
The pin was on a commons branch from 2026-11-01 (the second branch pin, in `etc/canon-pin.json`'s history), and on 2026-12-02 commons `main` was 2,914 commits ahead of it.
To end a branch pin, push the re-bless to commons `main` as one commit, then `node etc/sync-canon.mjs --bump <that sha> --ref main`; commons `main` is not protected.
There is no deadline after which the note turns fatal, because a fatal check would reverse the flow this section designs; whether to set one is Meng's.

## 6. Not decided here

- Whether a blessed dir's `tests/` goldens are owned by canon or generated by l4-ide's harness and
  pushed. §3.2 assumes canon owns them and l4-ide reads them.
- What to do when a blessed dir stops parsing because the _language_ moved (a keyword promoted,
  as `EVERY` was in #360): re-bless, or unbless and note. Probably re-bless in the same pin bump.
- Whether `jl4/examples/legal/` single-file subjects should also be in canon eventually. The
  ruling says staying is fine; it does not say forever.
