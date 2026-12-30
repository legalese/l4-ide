"""Tests of the oracle program itself.  They need no l4: `python3 etc/norm-log-oracle/ci.py --selftest`.

What l4 would print is made up here (printed below), so that each thing that has to make a run
fail is seen to make it fail.
"""
import collections
import copy
import os
import re
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import ci
import gen
import model
import mutants
import run
import sim

REFUSED = ("A read of the norm log was made inside a compound (an AND, an OR or an EVERY barrier) that had decided by the instant it asks about, "
           "and evaluation stops here.")
AFTER = "a norm-log read (OUTSTANDING) cannot be answered: the read asks as at 9, but the contract has only reached 3: an instant after the clock cannot be answered"

# The rules that may be made wrong without a read noticing.  known.json gives the reason for each.  A name is added here and
# there together, by a change that says why the rule cannot be told apart, and never to make a run pass.
NOT_CAUGHT = {"expires_ror_undated_breach", "lost_rand_lets_go_that_day", "ended_choice_hides_nothing",
              "lost_rand_loses_its_remedy", "failed_choice_loses_its_remedy", "notice_tie_last_given", "notice_tie_by_time", "barrier_no_letgo"}


def printed(case, answer_of):
    """What `l4 run` prints for a case when answer_of(read index, (value, flags)) is True, False or a refusal's text."""
    exp = sim.simulate(case)
    out = []
    for i in range(len(case["probes"])):
        a = answer_of(i, exp[i])
        if exp[i][0] is None:
            a = AFTER
        log = ["  FATE armed MAY look1   [bearer=Obs, effective=0, observed=0, activation=1]"]
        if a is True:
            log.append("  FATE exercised MAY look1   [bearer=Obs, effective=1, observed=1, activation=1]")
        result = a if isinstance(a, str) else "  (PARTY Bob MUST a0 WITHIN 3 HENCE FULFILLED) RAND FULFILLED\n  NOTE: the clock stands at 1"
        out.append("Evaluation[%d] @ case.l4:1:1-2:2\n\nResult:\n%s\n\n\nNorm log:\n%s\n\nTrace:\n  (no trace captured)\n" % (i + 1, result, "\n".join(log)))
    return "\n\n".join(out) + "\n--STDERR--\n\n--EXIT 0--\n"


def as_the_oracle_says(i, expected):
    return expected[0]


def small_family(name="notice", n=6):
    settings = run.families()[name]
    return [gen.gen_case(name, settings["base"] + i, settings) for i in range(n)]


NOTHING_KNOWN = {"differences": [], "mutants_not_caught": []}


def failures(cases, answer_of, bounds=None, known=NOTHING_KNOWN):
    rows = run.compare(cases, {c["id"]: printed(c, answer_of) for c in cases})
    return run.check(rows, bounds or {run.family_of(cases[0]["id"]): 10}, known), rows


def pending_case(row):
    """A row of known.json alone, and the cases of its file."""
    known = run.load("known.json")
    return dict(known, differences=[row]), run.regression_cases(os.path.basename(row["file"]))


def made_up_row():
    """(known, cases, answers): a pending row for a flag that a random family carries, and an l4 that differs on just those reads."""
    row = {"flag": "same-stamp-second-event", "issue": 1, "status": "pending", "about": "for this test", "file": "regressions/1-for-this-test.json"}
    return {"differences": [row], "mutants_not_caught": []}, small_family(), lambda i, e: (not e[0]) if row["flag"] in e[1] else e[0]


class WhatMakesARunFail(unittest.TestCase):
    def test_agreement_passes(self):
        bad, rows = failures(small_family(), as_the_oracle_says)
        self.assertEqual(bad, [])
        self.assertTrue(any(r["l4"] for r in rows) and any(r["l4"] is False for r in rows))

    def test_a_family_that_refuses_everything_fails(self):
        bad, _ = failures(small_family(), lambda i, e: REFUSED)
        self.assertTrue(any("no read was answered" in b for b in bad), bad)
        self.assertTrue(any("l4 refused 100.0% of its reads, over its bound of 10%" in b for b in bad), bad)

    def test_a_family_that_refuses_everything_fails_beside_families_that_do_not(self):
        settings = run.families()["until"]
        good = [gen.gen_case("until", settings["base"] + i, settings) for i in range(10)]
        refusing = small_family()
        texts = {c["id"]: printed(c, as_the_oracle_says) for c in good}
        texts.update({c["id"]: printed(c, lambda i, e: REFUSED) for c in refusing})
        bad = run.check(run.compare(good + refusing, texts), {"until": 10, "notice": 10}, NOTHING_KNOWN)
        self.assertEqual(len(bad), 2, bad)
        self.assertTrue(all("family notice" in b for b in bad), bad)

    def test_a_family_that_begins_to_refuse_fails_by_its_own_bound(self):
        bad, _ = failures(small_family(), lambda i, e: REFUSED if i % 4 == 0 else e[0])
        self.assertEqual(len(bad), 1, bad)
        self.assertIn("over its bound of 10%", bad[0])

    def test_a_family_without_a_bound_fails(self):
        bad, _ = failures(small_family(), as_the_oracle_says, bounds={"another": 10})
        self.assertTrue(any("no bound" in b for b in bad), bad)

    def test_one_difference_with_no_flag_fails(self):
        cases = small_family()
        i = next(i for i, (v, f) in sim.simulate(cases[2]).items() if v is not None and not f)
        texts = {c["id"]: printed(c, as_the_oracle_says) for c in cases}
        texts[cases[2]["id"]] = printed(cases[2], lambda j, e: (not e[0]) if j == i else e[0])
        bad = run.check(run.compare(cases, texts), {"notice": 10}, NOTHING_KNOWN)
        self.assertEqual(len(bad), 1, bad)
        self.assertIn("%s, read %d" % (cases[2]["id"], i), bad[0])
        self.assertIn("no flag", bad[0])

    def test_a_flagged_difference_with_no_row_fails(self):
        known, cases, answers = made_up_row()
        bad, _ = failures(cases, answers)
        self.assertTrue(bad and all("no row in known.json" in b for b in bad), bad)
        bad, _ = failures(cases, answers, known=known)
        self.assertEqual(bad, [])

    def test_a_stop_that_is_no_known_refusal_fails(self):
        bad, _ = failures(small_family(n=1), lambda i, e: "Division by zero" if i == 0 else e[0])
        self.assertTrue(any("no known refusal: Division by zero" in b for b in bad), bad)

    def test_a_record_party_that_has_met_an_event_may_not_be_refused_as_one_that_has_not(self):
        said = "a norm-log read (PERFORMED) cannot be answered: the party of the norm at line 9, activation 1 is %s, so a read that filters by party cannot place it"
        kinds = collections.Counter()
        for case in small_family("records", 18):
            unmet = {}
            exp = sim.simulate(case, unmet)
            for who in model.PARTIES:
                rows = run.compare([case], {case["id"]: printed(case, lambda i, e: said % ("only known as written (%s)" % who))})
                for i, row in enumerate(rows):
                    if exp[i][0] is not None:
                        self.assertEqual(row["kind"], "refused" if who in unmet[i] else "broken", (case["id"], i, who))
                        kinds[row["kind"]] += 1
            rows = run.compare([case], {case["id"]: printed(case, lambda i, e: said % "not yet known")})
            self.assertEqual({r["kind"] for r in rows} - {"future"}, {"broken"})
        self.assertGreater(min(kinds["refused"], kinds["broken"]), 50)

    def test_a_missing_result_and_a_file_that_l4_refuses_fail(self):
        case = small_family(n=1)[0]
        txt = printed(case, as_the_oracle_says)
        cut = txt[:txt.index("Evaluation[%d]" % len(case["probes"]))]
        self.assertTrue(any("no result" in b for b in run.check(run.compare([case], {case["id"]: cut}), {"notice": 10}, NOTHING_KNOWN)))
        self.assertTrue(any("evaluated nothing" in b for b in run.check(run.compare([case], {case["id"]: "case.l4: error\n--EXIT 1--"}), {"notice": 10}, NOTHING_KNOWN)))

    def test_a_read_after_the_clock_has_to_be_refused(self):
        case = next(c for c in small_family(n=20) if any(v is None for v, _ in sim.simulate(c).values()))
        rows = run.compare([case], {case["id"]: printed(case, as_the_oracle_says).replace(AFTER, "FULFILLED")})
        self.assertTrue(any("was not refused as one" in b for b in run.check(rows, {"notice": 10}, NOTHING_KNOWN)))

    def test_a_hand_written_case_that_is_now_refused_fails(self):
        cases = run.regression_cases("1456-a-decision-at-the-same-instant.json")
        answered = {(c["id"], i) for c in cases for i, e in enumerate(c["expected"]) if e["l4"] == "answers"}
        self.assertTrue(answered)
        rows = run.compare(cases, {c["id"]: printed(c, lambda i, e: REFUSED) for c in cases})
        bad, notes = ci.check_expected(cases, rows)
        self.assertEqual(len(bad), len(answered), bad)
        self.assertEqual(notes, [])
        rows = run.compare(cases, {c["id"]: printed(c, as_the_oracle_says) for c in cases})
        bad, notes = ci.check_expected(cases, rows)
        self.assertEqual(bad, [])
        self.assertTrue(notes and all("now answers this read" in n for n in notes), notes)


class KnownDifferences(unittest.TestCase):
    def test_a_row_that_differs_stays_and_one_that_no_longer_does_is_retired(self):
        for d in run.load("known.json")["differences"]:
            known, cases = pending_case(d)
            differs = {(c["id"], i) for c in cases for i, e in enumerate(c["expected"]) if e["l4"] == "differs"}
            self.assertTrue(differs, d["file"])
            today = {c["id"]: printed(c, lambda i, e, c=c: (not e[0]) if (c["id"], i) in differs else e[0]) for c in cases}
            rows = run.compare(cases, today)
            self.assertEqual(run.check_pending(rows, known), [])
            self.assertEqual(run.check(rows, {run.REGRESSIONS: 10}, known), [])
            mended = run.compare(cases, {c["id"]: printed(c, as_the_oracle_says) for c in cases})
            bad = run.check_pending(mended, known)
            self.assertEqual(len(bad), 1)
            self.assertIn("row for #%d no longer differs: retire it" % d["issue"], bad[0])

    def test_a_made_up_row_that_no_longer_differs_is_retired(self):
        known, cases, answers = made_up_row()
        texts = {c["id"]: printed(c, answers) for c in cases}
        self.assertNotIn("retire it", " ".join(run.check_pending(run.compare(cases, texts), known)))
        self.assertIn("#1 (pending): differing reads", run.pending_lines(run.compare(cases, texts), known)[0])
        mended = run.compare(cases, {c["id"]: printed(c, as_the_oracle_says) for c in cases})
        bad = run.check_pending(mended, known)
        self.assertEqual(len(bad), 1)
        self.assertIn("row for #1 no longer differs: retire it", bad[0])

    def test_with_no_row_the_run_says_so_and_no_flag_is_a_pending_one(self):
        self.assertEqual(run.pending_lines([], NOTHING_KNOWN), ["  none"])
        if not run.load("known.json")["differences"]:
            self.assertFalse([f for f, v in sim.FLAGS.items() if v[0] == "pending"])
            for c in run.regression_cases():
                self.assertNotIn("differs", {e["l4"] for e in c["expected"]}, c["id"])

    def test_a_row_whose_own_file_no_longer_differs_needs_another_file(self):
        known, cases, answers = made_up_row()
        bad = run.check_pending(run.compare(cases, {c["id"]: printed(c, answers) for c in cases}), known)
        self.assertEqual(len(bad), 1)
        self.assertIn("give the row another file", bad[0])

    def test_each_row_has_a_flag_a_file_and_the_rule_that_explains_it(self):
        for d in run.load("known.json")["differences"]:
            self.assertEqual(sim.FLAGS[d["flag"]][0], "pending")
            self.assertEqual(d["status"], "pending")
            self.assertTrue(os.path.basename(d["file"]).startswith("%d-" % d["issue"]), d)
            self.assertIn(d["explained_by"], mutants.MUTANTS)
            for c in run.regression_cases(os.path.basename(d["file"])):
                sim.make_wrong(d["explained_by"])
                try:
                    exp = sim.simulate(c)
                finally:
                    sim.make_wrong()
                for i, e in enumerate(c["expected"]):
                    self.assertEqual(exp[i][0], (not e["answer"]) if e["l4"] == "differs" else e["answer"], (c["id"], i))
        self.assertEqual({d["flag"] for d in run.load("known.json")["differences"]}, {f for f, v in sim.FLAGS.items() if v[0] == "pending"})


class RulesMadeWrong(unittest.TestCase):
    def test_every_rule_is_listed_and_every_listed_rule_is_there(self):
        with open(os.path.join(HERE, "sim.py"), encoding="utf-8") as f:
            text = f.read()
        text = text[text.index("class Flags"):]
        self.assertEqual(set(re.findall(r'"(\w+)" (?:not )?in MUT\b', text)), set(mutants.MUTANTS))

    def test_the_list_of_rules_that_no_read_notices_does_not_grow_silently(self):
        listed = run.load("known.json")["mutants_not_caught"]
        self.assertEqual({m["mutant"] for m in listed}, NOT_CAUGHT)
        self.assertEqual(len(listed), len(NOT_CAUGHT))
        self.assertTrue(all(len(m["reason"]) > 40 for m in listed))

    def test_a_rule_that_no_read_notices_fails_unless_it_is_listed(self):
        noticed = {m: [("until:1", 0)] for m in mutants.MUTANTS}
        self.assertEqual(ci.check_mutants(noticed, NOTHING_KNOWN), [])
        noticed["until_no_follow_after_breach"] = []
        bad = ci.check_mutants(noticed, NOTHING_KNOWN)
        self.assertEqual(len(bad), 1)
        self.assertIn("until_no_follow_after_breach", bad[0])
        self.assertEqual(ci.check_mutants(noticed, {"mutants_not_caught": [{"mutant": "until_no_follow_after_breach", "reason": "for this test"}]}), [])

    def test_a_listed_rule_that_a_read_notices_fails(self):
        noticed = {m: [("until:1", 0)] for m in mutants.MUTANTS}
        bad = ci.check_mutants(noticed, {"mutants_not_caught": [{"mutant": "ignore_bearer", "reason": "for this test"}]})
        self.assertEqual(len(bad), 1)
        self.assertIn("take it off the list", bad[0])

    def test_what_follows_an_ending_after_a_breach(self):
        """UNTIL-SPEC section 2, rule 2: the part was breached before its ending, and what follows still runs beside the breach."""
        settings = run.families()["breached-first"]
        cases = [gen.gen_case("breached-first", s, settings) for s in settings["ci"]["seeds"]]
        rows = run.compare(cases, {c["id"]: printed(c, as_the_oracle_says) for c in cases})
        self.assertGreaterEqual(len(ci.noticed_by("until_no_follow_after_breach", cases, ci.answers_of(rows))), 2)

    def test_the_oracle_is_right_again_after_a_rule_was_made_wrong(self):
        cases = small_family()
        before = [sim.simulate(c) for c in cases]
        ci.noticed_by("notice_ends_now", cases, {})
        self.assertEqual(sim.MUT, set())
        self.assertEqual([sim.simulate(c) for c in cases], before)


class TheData(unittest.TestCase):
    def test_every_flag_is_described_and_every_described_flag_is_used(self):
        with open(os.path.join(HERE, "sim.py"), encoding="utf-8") as f:
            text = f.read()
        text = text[text.index("class Flags"):]
        used = set()
        for call in re.findall(r"(?:flags|fl|unsure|tag)\.add\((.*)\)", text):
            used |= set(re.findall(r'"([a-z0-9-]+)"', call))
        self.assertEqual(used, set(sim.FLAGS))
        self.assertTrue(all(kind in ("open", "recorded", "pending") and where and what for kind, where, what in sim.FLAGS.values()))

    def test_the_hand_written_cases_say_what_the_oracle_says(self):
        cases = run.regression_cases()
        self.assertGreater(len(cases), 40)
        self.assertEqual(len({c["id"] for c in cases}), len(cases))
        for c in cases:
            exp = sim.simulate(c)
            for i, e in enumerate(c["expected"]):
                self.assertIs(exp[i][0], e["answer"], "%s: %s" % (c["id"], run.read_text(c, i)))
                self.assertIn(e["l4"], ("answers", "refuses", "differs"))

    def test_a_file_of_past_faults_names_its_issue_or_pull_request(self):
        for f in run.regression_files():
            doc = run.load(os.path.join(run.REGRESSIONS, f))
            number = doc.get("issue") or doc.get("pull_request")
            if number:
                self.assertTrue(f.startswith("%d-" % number), f)
            else:
                self.assertTrue(f.startswith("rules-"), f)

    def test_every_shape_of_every_family_is_in_the_fast_set(self):
        for name, s in run.families().items():
            seeds = s["ci"]["seeds"]
            self.assertEqual(len(seeds), len(set(seeds)), name)
            self.assertEqual({(x - s["base"]) % len(s["shapes"]) for x in seeds}, set(range(len(s["shapes"]))), name)
            for size in (s["ci"], s["large"]):
                self.assertLess(size["refused_when_measured"], size["refused_at_most"], name)
                self.assertLessEqual(size["refused_at_most"], size["refused_when_measured"] + 6, name)

    def test_reads_and_events_are_read_back_as_they_are_written(self):
        for c in small_family(n=8):
            for pr in c["probes"]:
                text = model.render_read(pr)
                self.assertEqual({k: pr[k] for k in ("word", "pat", "asof")}, model.parse_read(text))
            for ev in c["events"]:
                self.assertEqual(ev, model.parse_event(model.render_event(ev)))

    def test_what_is_not_covered_is_in_the_readme_word_for_word(self):
        with open(os.path.join(HERE, "README.md"), encoding="utf-8") as f:
            self.assertIn("```text\n%s\n```" % run.not_covered(), f.read())


class TheSameSeedGivesTheSameCase(unittest.TestCase):
    PROGRAM = ("import sys, hashlib; sys.path.insert(0, sys.argv[1]); import run, gen, sim, model; h = hashlib.sha256()\n"
               "for name, s in run.families().items():\n"
               "    for i in range(2 * len(s['shapes'])):\n"
               "        c = gen.gen_case(name, s['base'] + i, s); e = sim.simulate(c)\n"
               "        h.update(model.render_case(c).encode()); h.update(repr([(k, e[k][0], sorted(e[k][1])) for k in sorted(e)]).encode())\n"
               "print(h.hexdigest())")

    def test_whatever_the_hash_seed(self):
        digests = set()
        for hashseed in ("0", "1", "2"):
            env = dict(os.environ, PYTHONHASHSEED=hashseed)
            digests.add(subprocess.run([sys.executable, "-B", "-c", self.PROGRAM, HERE], stdout=subprocess.PIPE, check=True, env=env).stdout)
        self.assertEqual(len(digests), 1)

    def test_writing_a_case_twice_gives_the_same_text(self):
        for c in small_family():
            self.assertEqual(model.render_case(c), model.render_case(copy.deepcopy(c)))


if __name__ == "__main__":
    unittest.main()
