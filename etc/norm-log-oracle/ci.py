#!/usr/bin/env python3
"""The fast set of the norm-log oracle: what CI and the branch check run.

  python3 etc/norm-log-oracle/ci.py --l4 L4 [--jobs N] [--work DIR]
      put the reads of the CI set (families.json, "ci") and of regressions/ to l4, compare each with
      the oracle, and make the oracle's rules wrong one at a time to see that the reads would notice.
  python3 etc/norm-log-oracle/ci.py --selftest
      the tests of the program itself (test_oracle.py); they need no l4.

It exits 1, and says why, when: a family has no answered read; a read differs from the oracle and
carries no flag; a read differs and none of its flags has a row in known.json; l4 refuses more of a
family's reads than the family's bound; l4 stops with a text that is no known refusal, or gives no
result; a hand-written case that was answered is now refused; a row of known.json no longer differs;
a rule made wrong is noticed by no read and is not listed in known.json, or is listed and is noticed.
"""
import argparse
import os
import sys
import time

sys.dont_write_bytecode = True      # leave no __pycache__ in the repository
HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import gen
import mutants
import run
import sim

ENOUGH = 2      # reads that have to notice a rule made wrong; the search for more stops there unless --count-all


def ci_cases():
    """The cases of the CI set, family by family, and then the hand-written ones."""
    fams = run.families()
    out = []
    for name, settings in fams.items():
        out += [gen.gen_case(name, seed, settings) for seed in settings["ci"]["seeds"]]
    return out + run.regression_cases()


def ci_bounds():
    doc = run.load("families.json")
    bounds = {name: s["ci"]["refused_at_most"] for name, s in doc["families"].items()}
    bounds[run.REGRESSIONS] = doc["regressions"]["refused_at_most"]
    return bounds


# ------------------------------------------------------------------ the hand-written cases

def check_expected(cases, rows):
    """(failures, notes) for the hand-written cases, which say of each read whether l4 answers it, refuses it or differs."""
    bad, notes = [], []
    by = {(r["case"], r["read"]): r for r in rows}
    for c in cases:
        for i, e in enumerate(c.get("expected", ())):
            r = by[(c["id"], i)]
            where = "%s, read %d" % (c["id"], i)
            if r["oracle"] is not e["answer"]:
                bad.append("%s: the file says that the oracle answers %s, and it answers %s" % (where, e["answer"], r["oracle"]))
            if r["kind"] == "refused" and e["l4"] == "answers":
                bad.append("%s: l4 answered this read when the case was written and now refuses it (%s)" % (where, r["why"]))
            if r["kind"] == "agree" and e["l4"] == "refuses":
                notes.append("%s: l4 now answers this read, and rightly: write \"answers\" in the file" % where)
    return bad, notes


# ------------------------------------------------------------------ the rules made wrong

def answers_of(rows):
    """{case id: {read: l4's answer}} for the reads that l4 answered as the oracle does; one that differs already is a failure of its own, and would seem to notice every rule."""
    out = {}
    for r in rows:
        if r["kind"] == "agree":
            out.setdefault(r["case"], {})[r["read"]] = r["l4"]
    return out


def noticed_by(mutant, cases, answers, enough=None):
    """The reads that differ, with no flag, when one rule of the oracle is wrong: [(case id, read)], cut short at `enough` reads."""
    out = []
    sim.make_wrong(mutant)
    try:
        for c in cases:
            given = answers.get(c["id"])
            if not given:
                continue
            exp = sim.simulate(c)
            out += [(c["id"], i) for i, a in given.items() if exp[i][0] is not None and not exp[i][1] and exp[i][0] != a]
            if enough and len(out) >= enough:
                break
    finally:
        sim.make_wrong()
    return out


def run_mutants(cases, rows, enough=ENOUGH):
    """{mutant: the reads that notice it}, for every rule of mutants.py."""
    # The rare rules are noticed by the contracts that were added for them, which stand last in each family, and by the
    # hand-written cases: from the end, the search is short.
    cases, answers = list(reversed(cases)), answers_of(rows)
    return {m: noticed_by(m, cases, answers, enough) for m in mutants.MUTANTS}


def check_mutants(noticed, known):
    bad = []
    listed = {m["mutant"]: m["reason"] for m in known["mutants_not_caught"]}
    for name, reads in noticed.items():
        if not reads and name not in listed:
            bad.append("the rule %s (%s) can be made wrong without any read of this set noticing" % (name, mutants.MUTANTS[name][0]))
        if reads and name in listed:
            bad.append("the rule %s is listed in known.json as one that no read notices, and %s, read %d does: take it off the list" % ((name,) + reads[0]))
    for name in listed:
        if name not in noticed:
            bad.append("known.json lists the rule %s, which mutants.py does not have" % name)
    return bad


# ------------------------------------------------------------------ the run

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    run.add_l4_arguments(ap, required=False)
    ap.add_argument("--selftest", action="store_true", help="run the tests of the program itself, without l4")
    ap.add_argument("--count-all", action="store_true", help="count every read that notices a rule made wrong, and print the counts")
    a = ap.parse_args(argv)
    if a.selftest:
        import unittest
        return 0 if unittest.main(module="test_oracle", argv=["test_oracle"], exit=False).result.wasSuccessful() else 1
    if not a.l4:
        ap.error("--l4 is needed (or --selftest)")
    if not os.path.isfile(a.l4):
        ap.error("no such file: %s" % a.l4)

    t0 = time.time()
    known, bounds = run.load("known.json"), ci_bounds()
    cases = ci_cases()
    t1 = time.time()
    with run.Workdir(a.work) as work:
        texts = run.run_l4(cases, os.path.abspath(a.l4), a.lib, work, a.jobs, a.timeout)
    t2 = time.time()
    rows = run.compare(cases, texts)
    print("norm-log oracle, the fast set: %d contracts, %d reads (%d l4 processes at once, %.0f s)\n" % (len(cases), len(rows), a.jobs, t2 - t1))
    print(run.table(run.tally(rows), bounds))

    bad = run.check(rows, bounds, known) + run.check_pending(rows, known)
    worse, notes = check_expected(cases, rows)
    bad += worse
    print("\nknown differences (known.json):\n" + "\n".join(run.pending_lines(rows, known)))

    t3 = time.time()
    noticed = run_mutants(cases, rows, None if a.count_all else ENOUGH)
    caught = [m for m, reads in noticed.items() if reads]
    print("\nrules made wrong on purpose: %d of %d noticed (%.0f s)" % (len(caught), len(noticed), time.time() - t3))
    if a.count_all:
        for m, reads in noticed.items():
            print("  %-36s %4d reads in %3d contracts" % (m, len(reads), len({c for c, _ in reads})))
    listed = known["mutants_not_caught"]
    print("not noticed, and listed in known.json with the reason: " + ", ".join(m["mutant"] for m in listed))
    thin = [m for m in caught if len(noticed[m]) < ENOUGH]
    if thin:
        notes.append("noticed by one read only: " + ", ".join(thin))
    bad += check_mutants(noticed, known)

    print("\n" + run.not_covered())
    if notes:
        print("\nnotes:\n" + "\n".join("  - " + n for n in notes))
    print("\n%.0f s in all" % (time.time() - t0))
    if bad:
        run.print_failures(bad)
        return 1
    print("OK: no read differs but for the known differences, and every rule made wrong is noticed but for the listed ones")
    return 0


if __name__ == "__main__":
    sys.exit(main())
