# Forgotten "subject to" and "notwithstanding": `l4 lint`

Checked against `unstable` c68578ed20 on 2026-12-30: docs, tests, code, and runs of an `l4` built from 9d3f151133, with the same lint.
`main` (release 1.7.126) has no `l4 lint`, and lacks nothing that it needs.

"Subject to section 3, a licensee may trade" means that section 3 wins.
A rule that quotes this and never asks section 3 answers `TRUE` wrongly, without a warning.

```l4
@ref Licensing Act s 5 — "Subject to section 3, a licensee may trade between 8am and 10pm."
GIVEN hour IS A NUMBER, metres IS A NUMBER
GIVETH A BOOLEAN
`s 5 — may trade` hour metres MEANS hour AT LEAST 8 AND hour AT MOST 22

GIVEN metres IS A NUMBER
GIVETH A BOOLEAN
`s 3 — near a school` metres MEANS metres LESS THAN 100
```

```text
trade.l4:4: lint/missing-conjunct: `s 5 — may trade`
    says "subject to section 3" (read in @ref)
    but its body reaches none of: `s 3 — near a school`
```

``AND NOT `s 3 — near a school` metres`` mends it.

## The rules

- L1. The words are read in the rule's `@ref`, its name, and the text quoted in its body; not in comments or `@desc`.
- L2. The phrases are "subject to", "except as provided in", "notwithstanding" and "despite", with a numbered provision in the clause.
  "Subject to tax" is none, "sections 3 and 4" are two; "subsection (2)" in `s 5(1)` is section 5(2).
- L3. The rule for section 3 is found by its name: `s 3 …`, `section 3 …`, also `reg`, `Art`, `clause`, `Sch`.
  A heading `§ Section 3` does not count; for section 3(2) without a rule, that for section 3 is taken.
- L4. After "subject to", the rule must reach the other by calls, also through a helper; a rule that calls both, or a call the other way, counts too.
  Else `lint/missing-conjunct`.
- L5. After "notwithstanding" either rule may call the other, or a third may call both.
  Else `lint/override-unwired`.
- L6. It sees that there is a call, not that it is right: without the `NOT` there is no finding either.
- L7. What cannot be judged is counted, and `--all` lists it: no rule of that number, "sections 3 to 5", "any other provision", another Act.
  Each file is judged alone: a forgotten section 3 in an imported file is only `target-not-encoded`.
- L8. The exit status stays 0 with findings, unless `--strict` (1); for a file that cannot be checked it is 1.

Ours misses, without counting it, a phrase split over two quotations: `"Subject to" ... "section 3, …"` (#1649).

## Who decided

Meng, 2026-09-05: first this check, from calls that exist, and no new word; "temporary", since "in the long run I expect actual keywords to define relations".
On 2026-12-03, the name.
Chosen in building: L8, quotations in L1, what L4 and L5 accept.

## Tests to take

`main` reads all: `jl4/tests-cli/fixtures/lint-*.l4` (five), `doc/reference/lint/overrides-*.l4` (two).
To read: `jl4-core/test/OverrideLintSpec.hs`.

## The design record

[SUBJECT-TO-NOTWITHSTANDING-SPEC §12.1](../todo/SUBJECT-TO-NOTWITHSTANDING-SPEC.md).
What it cannot catch: [overrides](../../doc/reference/lint/overrides.md).
