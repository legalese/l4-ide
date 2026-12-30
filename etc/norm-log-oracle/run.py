#!/usr/bin/env python3
"""Run `l4 run` on cases, read what it printed, and compare it with the oracle (sim.py).

  python3 etc/norm-log-oracle/run.py large --l4 L4 [--jobs N] [--family NAME ...] [--work DIR]
      the large run: every family of families.json at its full size (3,785 contracts), then the table,
      the checks and the known differences.  CI does not run it.
  python3 etc/norm-log-oracle/run.py show CASE [--l4 L4] [--read N] [--wrong RULE]
      one case: its L4 text, and for each read the oracle's answer, its flags and, with --l4, what l4
      answered.  CASE is `family:seed` or `regressions/FILE.json:NAME`.

The fast set that CI runs, with every check, is ci.py.
"""
import argparse
import collections
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True      # leave no __pycache__ in the repository
HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import gen
import model
import sim

LIBRARIES = os.path.normpath(os.path.join(HERE, "..", "..", "jl4-core", "libraries"))


# ------------------------------------------------------------------ the data files

def load(name):
    with open(os.path.join(HERE, name), encoding="utf-8") as f:
        return json.load(f)


def families():
    return load("families.json")["families"]


REGRESSIONS = "regressions"      # the name of the family that holds the cases of regressions/


def regression_files():
    return sorted(f for f in os.listdir(os.path.join(HERE, REGRESSIONS)) if f.endswith(".json"))


def regression_cases(name=None):
    """The cases of regressions/*.json, in the shape the generators give, with what each read is expected to do."""
    out = []
    for f in ([name] if name else regression_files()):
        doc = load(os.path.join(REGRESSIONS, f))
        for c in doc["cases"]:
            events = [model.parse_event(t) for t in c["events"]]
            case = {"id": "%s/%s:%s" % (REGRESSIONS, f, c["name"]), "contract": model.complete(c["contract"]), "events": events,
                    "defs": {k: model.complete(v) for k, v in c.get("defs", {}).items()}, "probes": [], "expected": [], "shape": f[:-5]}
            if c.get("dates"):
                case["dates"] = c["dates"]
            for r in c["reads"]:
                pr = model.parse_read(r["read"])
                pr["k"] = r.get("after_event", len(events))
                pr["delta"] = r.get("later", 0.5)
                case["probes"].append(pr)
                case["expected"].append({"answer": r["answer"], "l4": r.get("l4", "answers")})
            out.append(case)
    return out


def family_of(case_id):
    return REGRESSIONS if case_id.startswith(REGRESSIONS + "/") else case_id.split(":")[0]


def case_of(case_id):
    """The case that an id names."""
    if family_of(case_id) == REGRESSIONS:
        name = case_id[len(REGRESSIONS) + 1:].split(":")[0]
        return next(c for c in regression_cases(name) if c["id"] == case_id)
    fam, seed = case_id.split(":")
    return gen.gen_case(fam, int(seed), families()[fam])


# ------------------------------------------------------------------ running l4

def file_name(case_id):
    return re.sub(r"[^A-Za-z0-9._-]", "-", case_id)


def run_one(l4, lib, path, timeout):
    env = dict(os.environ, JL4_LIBRARY_PATH=lib)
    try:
        p = subprocess.run([l4, "run", path], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout, env=env)
    except subprocess.TimeoutExpired:
        return "--TIMEOUT-- after %d s\n" % timeout
    return "%s\n--STDERR--\n%s\n--EXIT %d--\n" % (p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace"), p.returncode)


def run_l4(cases, l4, lib, work, jobs, timeout):
    """Write each case as L4 under `work`, run l4 on each, and return {case id: what l4 printed}."""
    os.makedirs(work, exist_ok=True)
    paths = {}
    for case in cases:      # written before any l4 starts: model.render_case keeps its state in module variables, so it is not for threads
        paths[case["id"]] = os.path.join(work, file_name(case["id"]))
        with open(paths[case["id"]] + ".l4", "w", encoding="utf-8") as f:
            f.write(model.render_case(case))
    texts = {}
    with concurrent.futures.ThreadPoolExecutor(max(1, jobs)) as pool:
        for cid, txt in zip(paths, pool.map(lambda p: run_one(l4, lib, p + ".l4", timeout), paths.values())):
            texts[cid] = txt
            with open(paths[cid] + ".txt", "w", encoding="utf-8") as f:
                f.write(txt)
    return texts


# ------------------------------------------------------------------ reading what l4 printed

END_OF_RESULT = re.compile(r"\n\n(?=Notes:|Norm log:|Trace:|Evaluation\[)")
# what a result starts with when the run went through; any other text is a stop
WENT_THROUGH = ("FULFILLED", "BREACH", "DEONTIC", "(", "PARTY", "EVERY", "REFUSE")


def parse_output(txt):
    """{read index: {"result": text, "exercised": bool}}, or None when l4 evaluated nothing (it refused the file)."""
    txt = txt.split("\n--STDERR--\n", 1)[0]
    i = txt.find("Evaluation[1]")
    if i < 0:
        return None
    recs = {}
    for b in re.split(r"\n(?=Evaluation\[\d+\] @)", txt[i:]):
        n = re.match(r"Evaluation\[(\d+)\] @", b)
        if not n:
            continue
        r = b.split("Result:\n", 1)
        recs[int(n.group(1)) - 1] = {"result": END_OF_RESULT.split(r[1], 1)[0].strip() if len(r) > 1 else "",
                                     "exercised": bool(re.search(r"FATE exercised MAY %s" % model.LOOK, b))}
    return recs


AFTER_THE_CLOCK = "after the clock"
# A refusal is known by words of its message.  A stop with none of these texts is not counted as a refusal: the run fails and prints it.
REFUSALS = [
    (AFTER_THE_CLOCK, ("an instant after the clock cannot be answered",)),
    ("inside a compound that had decided", ("A read of the norm log was made inside a compound",)),
    ("beside a side that decides a compound", ("read each other's records", "decides a compound")),
    ("beside a side that writes at the same event", ("read each other's records", "at the same event")),
    ("a group's deadline shown later", ("the group deadline of the barrier at line", "passed at")),
    ("a breach logged before its cause was shown", ("a breach that the norm at line", "is logged at")),
    ("a choice whose fulfilment carries no time", ("cannot be answered", "was fulfilled, and")),
    ("a failure on the dropped side of a choice", ("cannot be answered", "that was dropped when the other side was fulfilled")),
]


# What l4 says, and only for the family whose parties are records (family `records`), of a read about a
# party that is a definition bound to a record and that no event has met: the machine knows it only as it
# was written, and says so (legalese/l4-ide#1594, NORM-LOG-SPEC N7 rule 4).  A name is known when the norm is armed.
# The words are not enough: `compare` asks the oracle whether that party has a norm that no event has met.
UNMET = "a record party that no event has met"
RECORD_REFUSALS = [(UNMET, ("is only known as written", "a read that filters by party cannot place it"))]


def party_as_written(rec):
    """Whom a refusal of the kind UNMET is about: "... is only known as written (Bob), ..."."""
    m = re.search(r"is only known as written \((.*?)\),", " ".join(rec["result"].split()))
    return m.group(1) if m else None


def classify(rec, records=False):
    """("T"|"F", None), ("R", the refusal's name) or ("?", the text) for a stop that is no known refusal."""
    if rec["result"].startswith(WENT_THROUGH):
        return ("T" if rec["exercised"] else "F"), None
    text = " ".join(rec["result"].split())
    for name, words in (REFUSALS + RECORD_REFUSALS if records else REFUSALS):
        if all(w in text for w in words):
            return "R", name
    return "?", text[:300] or "(an empty result)"


# ------------------------------------------------------------------ comparing

def read_text(case, i):
    pr = case["probes"][i]
    return "%s, put at %s after event %d of %d" % (model.render_read(pr), model.fnum(model.probe_time(case, pr)), pr["k"], len(case["events"]))


def compare(cases, texts):
    """One row per read.  kind: agree, differ, refused, future (as of an instant after the clock, refused), broken (what cannot be compared)."""
    rows = []
    for case in cases:
        recs = parse_output(texts[case["id"]])
        unmet = {}
        exp = sim.simulate(case, unmet)
        for i in range(len(case["probes"])):
            value, flags = exp[i]
            row = {"case": case["id"], "family": family_of(case["id"]), "shape": case.get("shape"), "read": i, "oracle": value,
                   "flags": sorted(flags), "l4": None, "why": None}
            if recs is None:
                row.update(kind="broken", why="l4 evaluated nothing in the file: " + " ".join(texts[case["id"]].split())[:300])
            elif i not in recs:
                row.update(kind="broken", why="l4 printed no result for this read")
            else:
                act, what = classify(recs[i], bool(case.get("records")))
                if act == "?":
                    row.update(kind="broken", why="l4 stopped with a text that is no known refusal: " + what)
                elif value is None:
                    ok = act == "R" and what == AFTER_THE_CLOCK
                    row.update(kind="future" if ok else "broken", flags=[], why=None if ok else "a read as of an instant after the clock was not refused as one")
                elif act == "R" and what == AFTER_THE_CLOCK:
                    # not this read, but one in a PROVIDED of the contract, which stops the whole run: the oracle marks that too
                    ok = "guard-asof-in-future" in flags
                    row.update(kind="refused" if ok else "broken",
                               why="after the clock, in a PROVIDED of the contract" if ok else "refused as a read after the clock, which it is not")
                elif act == "R" and what == UNMET and party_as_written(recs[i]) not in unmet[i]:
                    row.update(kind="broken", why="refused because no event has met the party %s, but every norm of theirs that the read can be about has met one" % party_as_written(recs[i]))
                elif act == "R":
                    row.update(kind="refused", why=what)
                else:
                    row.update(l4=(act == "T"), kind="agree" if (act == "T") == value else "differ")
            rows.append(row)
    return rows


def tally(rows, by="family"):
    """{family: Counter}: contracts, put, future, answered, agree, differ, refused, broken; flagged ones as `agree flagged`, `differ flagged`; refusals by name."""
    out = collections.OrderedDict()
    seen = set()
    for r in rows:
        t = out.setdefault(r["family"] if by == "family" else (r["family"], r["shape"]), collections.Counter())
        if r["case"] not in seen:
            seen.add(r["case"])
            t["contracts"] += 1
        t["put"] += 1
        t[r["kind"]] += 1
        if r["kind"] in ("agree", "differ"):
            t["answered"] += 1
            if r["flags"]:
                t[r["kind"] + " flagged"] += 1
        if r["kind"] == "refused":
            t["refused: " + r["why"]] += 1
    return out


def refused_share(t):
    """Of the reads that the oracle can answer (all but those after the clock), the percentage that l4 refused."""
    n = t["answered"] + t["refused"]
    return 100.0 * t["refused"] / n if n else 0.0


def table(tallies, bounds):
    """The table that every run prints.  `differ` counts every difference; the flagged ones are in the last column."""
    head = ["family", "contracts", "reads put", "after the clock", "answered", "agree", "differ", "refused", "share", "bound", "flagged: agree", "flagged: differ"]
    lines = []
    total = collections.Counter()
    for fam, t in tallies.items():
        name = fam if isinstance(fam, str) else "%s %s" % fam
        total.update(t)
        lines.append([name, t["contracts"], t["put"], t["future"], t["answered"], t["agree"], t["differ"], t["refused"], "%.1f%%" % refused_share(t),
                      "%g%%" % bounds[fam] if fam in bounds else "-", t["agree flagged"], t["differ flagged"]])
    lines.append(["all", total["contracts"], total["put"], total["future"], total["answered"], total["agree"], total["differ"], total["refused"],
                  "%.1f%%" % refused_share(total), "-", total["agree flagged"], total["differ flagged"]])
    cells = [head] + [[str(c) for c in l] for l in lines]
    widths = [max(len(r[i]) for r in cells) for i in range(len(head))]
    out = ["  ".join(c.ljust(w) if i == 0 else c.rjust(w) for i, (c, w) in enumerate(zip(r, widths))).rstrip() for r in cells]
    names = collections.Counter({k[len("refused: "):]: v for k, v in total.items() if k.startswith("refused: ")})
    out.append("")
    out.append("refused, by name: " + ("; ".join("%s %d" % (k, v) for k, v in names.most_common()) or "none"))
    return "\n".join(out)


# ------------------------------------------------------------------ the checks

def check(rows, bounds, known):
    """What makes a run fail, as a list of sentences (empty: the run is good).  `known` is known.json."""
    bad = []
    tallies = tally(rows)
    pending = {d["flag"]: d for d in known["differences"]}
    for fam, t in tallies.items():
        if not t["answered"]:
            bad.append("family %s: no read was answered, so nothing was compared" % fam)
        if fam not in bounds:
            bad.append("family %s: no bound on its refused reads in families.json" % fam)
        elif refused_share(t) > bounds[fam]:
            bad.append("family %s: l4 refused %.1f%% of its reads, over its bound of %g%%" % (fam, refused_share(t), bounds[fam]))
    for r in rows:
        where = "%s, read %d" % (r["case"], r["read"])
        if r["kind"] == "broken":
            bad.append("%s: %s" % (where, r["why"]))
        elif r["kind"] == "differ" and not r["flags"]:
            bad.append("%s: the oracle says %s, l4 says %s, and no flag is on the read" % (where, r["oracle"], r["l4"]))
        elif r["kind"] == "differ" and not any(f in pending for f in r["flags"]):
            bad.append("%s: the oracle says %s, l4 says %s; the flags on the read (%s) have no row in known.json" % (where, r["oracle"], r["l4"], ", ".join(r["flags"])))
    return bad


def check_pending(rows, known):
    """A row of known.json that no longer differs is retired by the change that mended it."""
    bad = []
    for d in known["differences"]:
        reads = [r for r in rows if r["kind"] == "differ" and d["flag"] in r["flags"]]
        own = [r for r in reads if r["case"].startswith(d["file"] + ":")]
        if not reads:
            bad.append("row for #%d no longer differs: retire it (README.md, \"Retire a known difference\")" % d["issue"])
        elif not own:
            bad.append("row for #%d: its file %s no longer differs, but %d other reads still do (first: %s, read %d): give the row another file"
                       % (d["issue"], d["file"], len(reads), reads[0]["case"], reads[0]["read"]))
    return bad


def pending_lines(rows, known):
    out = []
    for d in known["differences"]:
        n = [r for r in rows if r["kind"] == "differ" and d["flag"] in r["flags"]]
        out.append("  #%d (%s): differing reads %d, contracts %d. %s" % (d["issue"], d["status"], len(n), len({r["case"] for r in n}), d["about"]))
    return out or ["  none"]


def not_covered():
    with open(os.path.join(HERE, "NOT-COVERED.txt"), encoding="utf-8") as f:
        return f.read().rstrip()


def print_failures(bad, limit=40):
    print("\nFAILED (%d):" % len(bad))
    for b in bad[:limit]:
        print("  - " + b)
    if len(bad) > limit:
        print("  - and %d more" % (len(bad) - limit))
    print("\nTo look at one case: python3 etc/norm-log-oracle/run.py show CASE --l4 L4")


# ------------------------------------------------------------------ the command line

class Workdir:
    """Where the .l4 files and l4's output go: the directory asked for, kept, or a temporary one that is removed."""

    def __init__(self, path):
        self.keep = path is not None
        self.path = os.path.abspath(path) if path else tempfile.mkdtemp(prefix="norm-log-oracle.")

    def __enter__(self):
        return self.path

    def __exit__(self, *exc):
        if not self.keep:
            shutil.rmtree(self.path, ignore_errors=True)


def add_l4_arguments(ap, required=True):
    ap.add_argument("--l4", required=required, help="the l4 to test")
    ap.add_argument("--lib", default=LIBRARIES, help="JL4_LIBRARY_PATH for it (default: this repository's jl4-core/libraries)")
    ap.add_argument("--jobs", type=int, default=min(4, os.cpu_count() or 1), help="how many l4 processes at once (default: the processors, at most 4)")
    ap.add_argument("--timeout", type=int, default=300, help="seconds allowed to one l4 process (default 300)")
    ap.add_argument("--work", help="keep the .l4 files and l4's output in this directory (default: a temporary one, removed)")


def cmd_large(a):
    fams = families()
    known = load("known.json")
    names = a.family or list(fams)
    for n in names:
        if n not in fams:
            raise SystemExit("no family %r; there are: %s" % (n, ", ".join(fams)))
    rows = []
    with Workdir(a.work) as work:
        for n in names:
            t0 = time.time()
            s = fams[n]
            cases = [gen.gen_case(n, seed, s) for seed in range(s["large"]["first_seed"], s["large"]["first_seed"] + s["large"]["contracts"])]
            rows += compare(cases, run_l4(cases, os.path.abspath(a.l4), a.lib, os.path.join(work, n), a.jobs, a.timeout))
            print("%s: %d contracts, %.0f s" % (n, len(cases), time.time() - t0), flush=True)
    bounds = {n: fams[n]["large"]["refused_at_most"] for n in names}
    print()
    print(table(tally(rows, by="shape"), {}))
    print()
    print(table(tally(rows), bounds))
    print("\nknown differences:\n" + "\n".join(pending_lines(rows, known)))
    bad = check(rows, bounds, known)
    print("\n" + not_covered())
    if bad:
        print_failures(bad)
        return 1
    print("\nOK: no read differs but for the known differences")
    return 0


def cmd_show(a):
    if a.wrong:
        sim.make_wrong(a.wrong)
    case = case_of(a.case)
    print(model.render_case(case))
    exp = sim.simulate(case)
    recs = None
    if a.l4:
        with Workdir(a.work) as work:
            txt = run_l4([case], os.path.abspath(a.l4), a.lib, work, 1, a.timeout)[case["id"]]
        recs = parse_output(txt)
        if recs is None:
            print(txt)
    for i in range(len(case["probes"])):
        if a.read is not None and i != a.read:
            continue
        value, flags = exp[i]
        line = "read %d (p%d): %s\n    oracle: %s" % (i, i, read_text(case, i), "refuse (after the clock)" if value is None else value)
        if value is not None and flags:
            line += "   flags: " + ", ".join(sorted(flags))
        if recs is not None:
            act, what = classify(recs[i], bool(case.get("records"))) if i in recs else ("?", "no result")
            line += "\n    l4:     " + {"T": "True", "F": "False", "R": "refused: %s" % what, "?": "stopped: %s" % what}[act]
        print(line)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    g = sub.add_parser("large", help="every family at its full size")
    add_l4_arguments(g)
    g.add_argument("--family", action="append", help="only this family (may be given again)")
    s = sub.add_parser("show", help="one case")
    s.add_argument("case")
    s.add_argument("--read", type=int, help="only this read")
    s.add_argument("--wrong", help="with this rule of the oracle made wrong (mutants.py)")
    add_l4_arguments(s, required=False)
    a = ap.parse_args(argv)
    return {"large": cmd_large, "show": cmd_show}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
