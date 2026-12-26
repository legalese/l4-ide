# Red team `dyn`: re-check of proposal version 3

Reviewer id `dyn`, 2026-11-30, against `specs/todo/SECTION-GIVEN-FACTORING-PROPOSAL.md` at commit `0f3631d8a`.
Scope is the narrow question put to me: my own witnesses, the failure modes of my first report's §2, §3.3's account of `p2b`, §5's "no precedent", and §12's rows for my probes.
"Today" means a run on `redteam/l4-snapshot`; an answer "under version 3" is my reading of a quoted rule, not a run.
New probes are `v3a.l4`, `v3b.l4`, `v3c.l4`, `v3d.l4` in `redteam/dyn/`.

## 1. Verdict

**SURVIVES under B1-a**, from this angle.
Fill by declaration identity removes the mechanism behind `dyn-1`, `dyn-2`, `dyn-5` and `dyn-6`, and §3.2's needs passing up does not bring back any of the five failure modes: a callee's value can differ between two call paths only where a `WITH` is written on one of them.
What is left is one silent hole at the request boundary (v3-1, which the proposal names but does not make a condition), one inaccuracy in the `p2b` account (v3-2), and three small gaps.
Under B1-c my first report's `dyn-2` stands unchanged.

## 2. My witnesses against version 3 (B1-a, B7-a)

| witness                                          | version 3, my reading                                                                                                                                                                                                | still breaks?                       |
| ------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------- |
| `dyn-1`, `p1a.l4`, two sections' `threshold`     | `may join` needs both declarations ("the need is the declaration itself, carried by identity, not a name", §3.2), each takes its own default at the root, `FALSE` as today, with a warning                           | no                                  |
| `dyn-1`, `p1b.l4`, root `WITH threshold IS 18`   | refused ("a `WITH` that names a spelling held by two needs is refused", §3.3), as today                                                                                                                              | no                                  |
| `dyn-2`, `p2b.l4`, binder `applicant`            | "a quantifier or lambda binder never supplies a heading input, even when it shares the input's spelling" (§3.3): `TRUE` as today, with a warning; renaming the binder changes nothing                                | no; see v3-2 for B1-c               |
| `dyn-2`, `p3.l4`, `WHERE applicant`              | same rule: `TRUE` as today, with a warning                                                                                                                                                                           | no                                  |
| `dyn-3`, rename of a heading input               | one declaration, so the rename is one edit; a root `WITH` of the old name supplies something the rule does not need, which `unread-implicit-supply` (kept by §4) refuses; not probed for a renamed name specifically | no inside L4; yes at requests, v3-1 |
| `dyn-3`, moving a rule to another section        | the moved rule's needs are unchanged, because a need follows what it reads and uses, not where it sits                                                                                                               | no                                  |
| `dyn-3`, library adds a defaulted heading input  | every importer's rule that uses it acquires the need; the default is taken "only at a root, where it is presumed and listed" (§3.5); no importer name can capture it                                                 | no capture; see v3-3                |
| `dyn-5`, name and type                           | a pun "is type-checked like any `WITH`; a mismatch is an error, not a reason to look further out" (§3.3); opened fields are no longer sources                                                                        | no                                  |
| `dyn-6`, top-level and imported names as sources | nothing is a source unless the call writes the pun                                                                                                                                                                   | no                                  |
| `dyn-4`, recursion under named-only              | §3.7 does not pursue named-only filling                                                                                                                                                                              | no                                  |

## 3. Findings, most severe first

### v3-1 (serious; silent; named by the proposal, not made a condition) — at the request boundary a need is still a spelling, and a stale spelling is a silent default

**Claim.**
Inside L4 a need is a declaration.
At a root it is supplied "by `WITH`, or by the request; failing that, by the input's `TYPICALLY`" (§3.2, rule 3), and a request names it by its spelling.
§3.5 records that `l4 batch` "ignores a request key the export does not take and reports success", and §12's last row says "unchanged unless §3.5's defect is repaired".
Put together: rename a heading input that has a `TYPICALLY`, and every client still sending the old key gets the default, `"status":"success"`.

**Why version 3 makes it matter more.**
"An importer's `@export` that uses a library rule needing `the rate` lists `the rate` in its schema" (§3.5).
So a library's heading-input spellings become request keys of every export downstream of it, in modules whose source never mentions them.
A library author renaming a defaulted heading input changes no L4 answer anywhere and silently defaults every downstream caller's supplied value.
This is the surviving piece of my M5 (the name is the interface) and of `dyn-3`.

**Witness.**
The proposal's own: the row `{"amount":3,"amuont":5}` answering 6 with success (§3.5, re-run by the parent session; I did not re-run it).

**Silent.**

**Repair.**
Make "an unknown request key is an error" part of the acceptance bar of §8, not a separate defect.
With it, the rename is loud at the first stale request.

### v3-2 (minor; accuracy of §3.3 and §12) — `p2b` under B1-c is refused at the directive as written, not `FALSE`

§3.3 says of `p2b.l4`: "under B1-c the binder fills it and the answer is `FALSE`", and §12's row says "`FALSE` under B1-c".
My first report said the same, and it was imprecise.
The directive supplies `applicant IS alice`.
Under B1-c the binder fills `is of age`'s need, so `every member is of age` no longer needs `applicant`, and §4 keeps `unread-implicit-supply`.

**Witness.**
`dyn/v3b.l4` writes the fill by hand (`all (GIVEN applicant YIELD `is of age` WITH applicant IS applicant) household`).
Today its directive `… WITH household IS (LIST alice, bob), applicant IS alice` is refused: `check/unread-implicit-supply`, "This call supplies `applicant` but `every member is of age` does not read it".
`dyn/v3d.l4` drops `applicant` from the root and answers `FALSE`; the variant with the binder renamed to `member` and the root's `applicant` kept answers `TRUE`.

So the accurate account is: under B1-c the directive as written is a check error (loud), the answer is `FALSE` once the root stops supplying `applicant`, and renaming the binder to `member` makes the original directive check again and answer `TRUE`.
This strengthens the case against B1-c in one respect: the binder's spelling decides not only the answer but whether the rule has the input at all, so it changes the rule's type and, for an `@export`, its request schema.

### v3-3 (minor; loud or shown) — a library adding a heading input changes every downstream export's schema with no edit downstream

This is the question "a defaulted heading input that every importer's export now silently presumes".
On my reading of §3.2 and §3.5 it is not a dynamic-scoping failure: the value is the library's own default, it is taken only at the root, and it is listed.
Two things remain.

- The importer's request schema gains an optional key although the importer's source did not change.
  That is visible only where the importer's `schema.golden` is under a goldened glob (`CLAUDE.md` §3.1); elsewhere nothing shows it.
- If the importer's export already has a need of the same spelling from another declaration, the export is refused ("a rule marked `@export` is refused if its facts include two of one name", `doc/reference/syntax/section-given.md`, "One name, one value").
  A library upgrade then breaks the importer's build, loudly, and the importer cannot qualify the key; the only way out is a bridge or a rename.
  The proposal should say which.

### v3-4 (minor; silent; cheap to close) — a pun that supplies a heading input with itself

`WITH applicant` means `WITH applicant IS applicant`, "the heading input named `applicant` takes the `applicant` in scope at the call" (§3.3).
If the binder that was meant is renamed and the pun is left, the right-hand `applicant` resolves to the heading input itself, and the pun becomes a no-op that still checks.

**Witness.**
`dyn/v3d.l4`, rule `renamed`: `all (GIVEN member YIELD `is of age` WITH applicant IS applicant) household` runs today and answers `TRUE`, where the version with the binder named `applicant` answers `FALSE`.

This is an incomplete rename under ordinary lexical shadowing, not a return of `dyn-2`: a consistent rename has to expand the pun to `WITH applicant IS member`, as it does for `{ x }` in JavaScript.
But the leftover is detectable exactly: a `WITH` whose value is the very declaration it supplies does nothing.

**Repair.**
Report it, as `unread-implicit-supply` already reports the other kind of `WITH` that does nothing.

### v3-5 (minor; gap in the text) — whether a `WHERE` or `LET` local carries a need

§3.2 says "a rule needs a heading input if it reads it".
It does not say whether a local definition that uses a reader is itself something a `WITH` can supply.
This is the one place the GHC pitfall quoted in §5 ("Adding a type signature dramatically changes the result") could re-enter, because that pitfall is exactly whether a local binding carries the parameter or closes over the enclosing one.

**Witness.**
Today the answer is "it does not, and trying is an error": `dyn/v3a.l4`, `` `via local` MEANS base WITH rate IS 5 WHERE base MEANS reader ``, is refused with `check/unread-implicit-supply`, "`base` does not read it".
`dyn/v3c.l4`, `(mid WITH rate IS 5) PLUS base WHERE base MEANS reader`, answers 6: the rule gets 5, the local gets the root's 1.

**Loud today.**
Version 3 should state that rule (a local's reads are its enclosing rule's needs, and a `WITH` on a local is refused) so the build does not choose the other one.

### v3-6 (minor; build question) — identity has to be stable across modules, and the B7 warning needs a way to be answered

- "Carried by identity" must mean a name that is the same in every module that sees the declaration.
  If it is a per-check `Unique`, a library reached by two import paths gives one declaration two identities, and a root would see two needs of one spelling and refuse.
  I did not test how identity crosses `IMPORT` today; the proposal should say what the identity is made of, and whether renaming a heading changes it.
- B7-a's warning fires on `p1a.l4`, which is the pattern R3 was ruled to allow, for as long as the file exists; nothing in §3.3 lets the author say "I mean two".
  A warning with no answer is switched off, and the one in `p2b.l4` goes with it.
  Either give the acknowledgement a spelling, or limit the warning to the cases where the caller's same-spelled name is its own `GIVEN`, a local or a binder.

## 4. The failure modes of my first report's §2, against §3.2

| mode                          | under version 3 with B1-a                                                                                                                                                                                                      |
| ----------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| M1, run-time lookup           | absent: the need is in the type and the fill is an argument                                                                                                                                                                    |
| M2, coincidence is a binding  | absent inside L4; present only at a root, where a spelling names a need and two needs of one spelling are refused                                                                                                              |
| M3, nothing at the use        | present by design for the same declaration only; a reader of an importing module cannot see from its text what a library rule needs, so the needs of a rule must be shown (hover, the schema, a printed list)                  |
| M4, edits act at a distance   | a new read deep in a library adds a need to every rule above it; that is inferred-constraint behaviour, it is in the type, and without a default it is reported when needed; no edit redirects a value except a written `WITH` |
| M5, the name is the interface | present at the request boundary only: v3-1                                                                                                                                                                                     |

"A rule's meaning depending on its caller": on my reading of rule 2 ("a need the use does not supply is filled from the caller's own need for the same declaration"), two uses of one rule receive different values only if a `WITH` is written on the path to one of them.
`dyn/v3c.l4` shows today's shape of that (`sum` answers 6, and 105 with the root supplying 100).
That is lexical and written, so the objection does not apply.

## 5. §5 and §12

- **"B1-c … has no precedent in the table"** is accurate as a statement about the table.
- **"An edit elsewhere cannot redirect a fill"** needs "except a written `WITH` on the path", which is the intended way to redirect one.
- **`NamedFieldPuns`, JavaScript `{ issuer }` and Rust's shorthand** are not in the relayed sources; they were recollection in my report and are recollection in §3.3 and §5.
- **§12, `dyn/p1a.l4` row**: agrees with my re-reading.
- **§12, `dyn/p2b.l4` row**: "`FALSE` under B1-c" should read "refused at the directive under B1-c, `FALSE` once the root stops supplying `applicant`" (v3-2).

## 6. Positions I change

- **B7.**
  I recommended an error against version 1 because the alternative was a silent fall-through to a default.
  Under §3.2 nothing silent sits behind a near miss, so a warning is right, on two conditions: it appears in `l4 check` and `l4 run` output and in the goldens, and v3-6's second point is answered.
- **B1.**
  Unchanged: B1-a.
  B1-b is acceptable from this angle; it is marked at the use, and its hazard is `RecordWildCards`' (a new heading input upstream silently captures a local at every marked call), which is narrower than B1-c's.
