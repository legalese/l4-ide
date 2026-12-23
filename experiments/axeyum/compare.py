#!/usr/bin/env python3
"""Give every .smt2 file under DIR to several solvers and compare the verdicts.

  compare.py DIR --solver NAME=CMD [--solver NAME=CMD ...] [--timeout S] [--jobs N] [--out FILE.tsv]

CMD reads SMT-LIB on standard input. The first solver is the reference.
A row is one script: name, then verdict, seconds and values (yes/no) per solver.
Exit status 1 if two solvers give opposite answers (sat against unsat).
"""
import argparse, collections, concurrent.futures as cf, pathlib, shlex, subprocess, sys, time

def ask(cmd, text, limit):
    t = time.monotonic()
    try:
        p = subprocess.run(cmd, input=text, capture_output=True, text=True, timeout=limit)
    except subprocess.TimeoutExpired:
        return "timeout", limit, "", ""
    dt = time.monotonic() - t
    lines = p.stdout.strip().split("\n", 1)
    v = lines[0].strip()
    rest = lines[1] if len(lines) > 1 else ""
    if v not in ("sat", "unsat", "unknown"):
        v = "crash" if p.returncode < 0 or p.returncode in (101, 134, 139) else "error"
    return v, dt, rest, p.stderr.strip()

def main():
    a = argparse.ArgumentParser()
    a.add_argument("dir"); a.add_argument("--solver", action="append", required=True)
    a.add_argument("--timeout", type=float, default=1.0); a.add_argument("--jobs", type=int, default=5)
    a.add_argument("--out"); a.add_argument("--only")
    o = a.parse_args()
    solvers = [(n, shlex.split(c)) for n, c in (s.split("=", 1) for s in o.solver)]
    files = sorted(pathlib.Path(o.dir).rglob("*.smt2"))
    if o.only:
        keep = set(pathlib.Path(o.only).read_text().split()); files = [f for f in files if str(f.relative_to(o.dir)) in keep]
    def one(f):
        text = f.read_text()
        return f, [ask(c, text, o.timeout) for _, c in solvers]
    with cf.ThreadPoolExecutor(o.jobs) as ex: rows = list(ex.map(one, files))
    names = [n for n, _ in solvers]
    out = open(o.out, "w") if o.out else None
    if out: print("script", *[f"{n}\t{n}_s\t{n}_values\t{n}_note" for n in names], sep="\t", file=out)
    clash, tally, why = [], collections.Counter(), collections.Counter()
    for f, rs in rows:
        vs = [r[0] for r in rs]; tally[tuple(vs)] += 1
        if {"sat", "unsat"} <= set(vs): clash.append((str(f), vs))
        for n, r in zip(names, rs):
            if r[0] in ("error", "crash", "unknown") or (r[0] == "sat" and not r[2].startswith("((")):
                why[(n, r[0], (r[3] or r[2]).split("\n")[0][:150])] += 1
        if out:
            print(f.relative_to(o.dir), *[f"{v}\t{dt:.3f}\t{'yes' if rest.startswith('((') else 'no'}\t{(err or '').splitlines()[0][:200] if err else ''}" for v, dt, rest, err in rs], sep="\t", file=out)
    print(f"{len(rows)} scripts, {o.timeout} s each"); print(*names, "count", sep="\t")
    for k, c in tally.most_common(): print(*k, c, sep="\t")
    print("\nwhy no usable answer:")
    for (n, v, w), c in why.most_common(25): print(c, n, v, w, sep="\t")
    print("\nOPPOSITE ANSWERS:", len(clash)); [print(" ", *x) for x in clash]
    sys.exit(1 if clash else 0)
main()
