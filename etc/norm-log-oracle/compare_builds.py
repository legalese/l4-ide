#!/usr/bin/env python3
"""Compare what two builds of l4 conclude, over any number of .l4 files.

    python3 etc/norm-log-oracle/compare_builds.py --old OLD_L4 --new NEW_L4 PATH [PATH ...]

A PATH is a .l4 file or a directory (searched for .l4 files, and for nothing else).
Each file is run with `l4 run` by both builds, and for each evaluation in it (each #TRACE, #EVAL and so on) the two RESULTS are compared:
the text under "Result:" up to the next section, which is FULFILLED, or a breach and who is blamed for it, or the obligations that are left.
Both builds run under the same fixed clock (JL4_FIXED_NOW, set to FIXED_NOW below unless it is already set), so that a ledger that prints the time of the run does not differ.
The notes and the norm log are NOT compared, because a change that mends the log is meant to change them; what this is for is to show that such a change moved no verdict.

A difference is counted in one of two ways.
"Through a read" is a difference where either result is, or leaves, the permission that the oracle's contracts use to read the norm log (`PARTY Obs MAY look...`), or is a refusal of a read ("a norm-log read ... cannot be answered"), or where whether that permission was exercised differs.
A read answers from the norm log, so a change to what the log says about a duty can change its answer: look at each one.
Every other difference is "the result differs": a verdict that moved.

It prints how many evaluations it compared and how many differ, and lists the ones that do, with both results.
The exit status is 0 when none differs, 1 when one does, and 2 when nothing was compared (no file evaluated in both builds), so that it can be used in a script.
It is a tool for a person making a change to the evaluator; it is not run by CI.
"""
import argparse, concurrent.futures, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
LIBRARIES = os.path.normpath(os.path.join(HERE, "..", "..", "jl4-core", "libraries"))
FIXED_NOW = "2026-12-01T00:00:00Z"   # the clock both builds run under, unless JL4_FIXED_NOW is set
END_OF_RESULT = re.compile(r"\n\n(?=Notes:|Norm log:|Trace:|Evaluation\[)")
# the permission of the oracle's cases that reads the norm log: exercised when the read answers yes, left in the result when it answers no
A_READ = re.compile(r"PARTY Obs MAY look\d+|^a norm-log read")


def run_one(l4, lib, path, timeout):
    path = os.path.abspath(path)   # the build runs in the file's own directory, so a relative path would not resolve there
    env = dict(os.environ, JL4_LIBRARY_PATH=lib)
    env.setdefault("JL4_FIXED_NOW", FIXED_NOW)   # a ledger prints the time of the run, which would differ between the two runs
    try:
        p = subprocess.run([l4, "run", path], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           timeout=timeout, env=env, cwd=os.path.dirname(os.path.abspath(path)))
    except subprocess.TimeoutExpired:
        return {"stop": "timeout after %d s" % timeout}
    out = p.stdout.decode("utf-8", "replace")
    i = out.find("Evaluation[1]")
    if i < 0:
        # nothing was evaluated: the two builds should then say the same thing, which is all that is compared
        return {"stop": "exit %d: %s" % (p.returncode, (out + p.stderr.decode("utf-8", "replace")).strip()[:300])}
    evals = {}
    for block in re.split(r"\n(?=Evaluation\[\d+\] @)", out[i:]):
        n = re.match(r"Evaluation\[(\d+)\] @ [^:]*:(\d+):", block)
        if not n:
            continue
        parts = block.split("Result:\n", 1)
        result = END_OF_RESULT.split(parts[1], 1)[0].strip() if len(parts) > 1 else ""
        evals[int(n.group(1))] = {"line": int(n.group(2)), "result": result,
                                  "exercised": bool(re.search(r"FATE exercised MAY look", block))}
    return {"evals": evals}


def files_under(paths):
    for p in paths:
        if os.path.isdir(p):
            for root, _, names in os.walk(p):
                for f in sorted(names):
                    if f.endswith(".l4"):
                        yield os.path.join(root, f)
        else:
            yield p


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--old", required=True, help="the build before the change")
    ap.add_argument("--new", required=True, help="the build with the change")
    ap.add_argument("--lib", default=LIBRARIES, help="JL4_LIBRARY_PATH for both (default: this repository's jl4-core/libraries)")
    ap.add_argument("--jobs", type=int, default=min(4, os.cpu_count() or 1))
    ap.add_argument("--timeout", type=int, default=300)
    ap.add_argument("--show", type=int, default=20, help="how many differences to print in full (default 20)")
    ap.add_argument("paths", nargs="+")
    a = ap.parse_args(argv)
    for which in ("old", "new"):
        build = getattr(a, which)
        if os.sep in build:
            build = os.path.abspath(build)   # a relative build would not resolve from the file's directory
        elif shutil.which(build):
            build = shutil.which(build)
        if not (os.path.isfile(build) and os.access(build, os.X_OK)):
            sys.exit("--%s is not an executable build: %s" % (which, build))
        setattr(a, which, build)
    files = list(files_under(a.paths))
    if not files:
        sys.exit("no .l4 file under %s" % " ".join(a.paths))

    def both(path):
        return path, run_one(a.old, a.lib, path, a.timeout), run_one(a.new, a.lib, path, a.timeout)

    compared = stopped = same_stop = diff_stop = 0
    diff_result, diff_read, diffs = 0, 0, []
    with concurrent.futures.ThreadPoolExecutor(max(1, a.jobs)) as pool:
        for path, old, new in pool.map(both, files):
            if "stop" in old or "stop" in new:
                stopped += 1
                if old.get("stop") == new.get("stop"):
                    same_stop += 1
                else:
                    diff_stop += 1
                    diffs.append((path, "-", "one build stops, the other does not, or they stop differently", old.get("stop", "ran"), new.get("stop", "ran")))
                continue
            for k in sorted(set(old["evals"]) | set(new["evals"])):
                o, n = old["evals"].get(k), new["evals"].get(k)
                compared += 1
                if o is None or n is None:
                    diffs.append((path, k, "an evaluation in only one build", o and o["result"], n and n["result"]))
                    diff_result += 1
                elif o["result"] != n["result"] or o["exercised"] != n["exercised"]:
                    through_a_read = bool(A_READ.search(o["result"]) or A_READ.search(n["result"])) or o["exercised"] != n["exercised"]
                    if through_a_read:
                        diff_read += 1
                    else:
                        diff_result += 1
                    diffs.append((path, o["line"], "through a read of the norm log" if through_a_read else "the result differs", o["result"], n["result"]))
    print("files: %d (%d stopped before evaluating, %d of them with the same message in both builds)" % (len(files), stopped, same_stop))
    print("evaluations compared: %d" % compared)
    print("results that differ, not through a read: %d" % diff_result)
    print("results that differ through a read of the norm log: %d" % diff_read)
    print("files where the builds stop differently, or only one stops: %d" % diff_stop)
    for path, where, what, o, n in diffs[: a.show]:
        print("\n%s:%s: %s\n  old: %s\n  new: %s" % (path, where, what, " ".join(str(o).split())[:400], " ".join(str(n).split())[:400]))
    if len(diffs) > a.show:
        print("\n(%d more not shown; --show N prints more)" % (len(diffs) - a.show))
    if compared == 0:
        # a comparison of nothing is no evidence: say so, and do not exit 0
        print("\nnothing was compared: no file evaluated in both builds (check that both builds run, and the paths)")
        sys.exit(2)
    sys.exit(1 if diffs else 0)


if __name__ == "__main__":
    main()
