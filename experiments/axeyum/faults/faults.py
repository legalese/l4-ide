#!/usr/bin/env python3
"""Break L4.Prove.Restate in one way at a time, and say which check catches it.

  faults.py --z3 Z3 --work DIR DIR_OF_SMT2 [DIR_OF_SMT2 ...] [--only NAME,NAME] [--seconds S] [--jobs N]

DIR_OF_SMT2 holds what `l4 prove --emit-smt` writes. Three checks:
  opposite   z3 says sat to one of the original and the restated script and unsat to the other
             (for the everyday question, only its sat against the original's unsat counts, and for
             the wider one, only its unsat against the original's sat)
  model      the original script does not hold at the values read back from a sat (z3 again)
  tests      jl4-core/test/ProveRestateSpec.hs fails
The unbroken module must pass all three, or the run stops. Exit 1 if a fault is caught by none.
"""
import argparse, collections, concurrent.futures as cf, glob, os, pathlib, shutil, subprocess, sys, time

ROOT = pathlib.Path(__file__).resolve().parents[3]
SRC = ROOT / "jl4-core/src/L4/Prove/Restate.hs"
# name: what is broken, the text in Restate.hs, what replaces it (and another such pair, where it takes two)
FAULTS = {
  "no-upper-bound": ("a floor k of t is held only to k <= t", "pure [lo, hi]", "pure [lo] <* pure hi"),
  "floor-off-by-one": ("a floor k of t may be t's floor or one less", 'one <- atom "1.0"', 'one <- atom "2.0"'),
  "strict-lower-bound": ("a floor k of t is held to k < t, so t cannot be whole", 'lo <- app "<=" [rk, t\']', 'lo <- app "<" [rk, t\']'),
  "scales-crossed": ("the two sides of a comparison are multiplied by each other's factor", "n' <- scale (l `div` d) n\n            m' <- scale (l `div` k) m", "n' <- scale (l `div` k) n\n            m' <- scale (l `div` d) m"),
  "sign-lost": ("dividing by a negative number forgets the sign", "scale (signum m * k) n", "scale k n"),
  "whole-from-either-arm": ("a number is taken to be whole if either arm of an implication says so", '(if pos then meet else Set.unions) [ea, eb]', 'Set.unions [ea, eb]'),
  "whole-from-either-disjunct": ("the same for an or", '(Just "or", xs@(_ : _)) -> (if pos then meet else Set.unions)', '(Just "or", xs@(_ : _)) -> Set.unions'),
  "whole-from-denied-and": ("the same for an and that is denied", '(Just "and", xs@(_ : _)) -> (if pos then Set.unions else meet)', '(Just "and", xs@(_ : _)) -> Set.unions'),
  "constructor-forgotten": ("two choices are equal if their fields are, whichever constructor each holds", 'build env "and" (held : there : es)', 'build env "and" es'),
  "divisor-misread": ("hundredths are read back as tenths", '((Just "to_real", [k]), (Just d, [])) -> pure (Over k d)', '((Just "to_real", [k]), (Just _, [])) -> pure (Over k "10.0")'),
  "fields-swapped": ("a record's fields are read back in reverse", "Built c ss -> SList (Atom c : map (value vs) ss)", "Built c ss -> SList (Atom c : map (value vs) (reverse ss))"),
  "zero-divisor-forgotten": ("a division whose divisor may be zero is left as it is", 'Just (Known n, _) | n /= 0 -> pure divided', '_ | True -> pure divided'),
  "zero-divisor-fixed": ("a division by zero is taken to be the numerator", "openValue f a = gets", 'openValue f a | f == "/" = pure a\n  openValue f a = gets'),
  "one-open-value": ("every division by zero has one value, whatever is divided", "openValue f a = gets", "openValue f a0 = let a = a0 * 0 in gets"),
  "as-written-unsat-kept": ("unsat to a script that was not restated is taken for a proof", '(Atom "unsat" : _, _) ->\n      Left (', '(Atom "unsat" : _, _) | Text.null txt ->\n      Left ('),
  "whole-numbers-too-far-apart": ("two whole numbers that differ are said to differ by 2 at least", 'SList [Atom "+", a, Atom "1.0"]', 'SList [Atom "+", a, Atom "2.0"]'),
  "whole-numbers-not-below": ("a whole number is said to be no less than what it is compared with", '[ apart (Atom a) (decimal n), apart (decimal n) (Atom a) ]', '[ SList [Atom "<=", decimal n, Atom a] ]'),
  "one-below-forgotten": ("a whole number below another is said to be 2 below it or more", 'apart (Atom a) (decimal n),', 'SList [Atom "or", SList [Atom "<=", SList [Atom "+", Atom a, Atom "2.0"], decimal n], SList [Atom "<=", decimal n, Atom a]],'),
  "one-above-forgotten": ("a whole number above another is said to be 2 above it or more", 'apart (decimal n) (Atom a) ]', 'SList [Atom "or", SList [Atom "<=", SList [Atom "+", decimal n, Atom "2.0"], Atom a], SList [Atom "<=", Atom a, decimal n]] ]'),
  "remainder-too-small": ("a remainder is held to 2 less than the divisor", "decimal (numerator k - 1)", "decimal (numerator k - 2)"),
  "quotient-shared": ("every division by one number has one quotient, whatever is divided", "key = renderSExpr (SList [n', d])", "key = renderSExpr d"),
  "quotient-without-divisor": ("one number divided by two others has one quotient", "key = renderSExpr (SList [n', d])", "key = renderSExpr n'"),
  "remainder-from-quotient": ("a remainder is the number less its quotient", 'else SList [Atom "-", n\', times q])', 'else SList [Atom "-", n\', Atom q])'),
  "div-and-mod-swapped": ("a div is read as a mod, and a mod as a div", 'if op == "div" then Atom q', 'if op == "mod" then Atom q'),
  "negative-divisor": ("a division by a negative number is taken as one by a positive", "Just k | k > 0, denominator k == 1", "Just k | k /= 0, denominator k == 1"),
  "contradiction-missed": ("unsat counts though the solver had said sat to a narrower question", '| says "unsat" txt, claimed ->', '| says "unsat" txt, claimed, False ->'),
  "rejection-missed": ("unsat counts though the solver's checker had rejected its proof of a wider one", '`Text.isInfixOf` why ->\n', '`Text.isInfixOf` why, False ->\n'),
  "wider-sat-refutes": ("a counterexample to the wider question is let through as one to the rule", 'Right proof | says "unsat" proof -> pure', 'Right proof -> pure', '    Right t | says "unsat" t -> Right t\n    _ -> Left "a wider', '    Right _ -> Right txt\n    _ -> Left "a wider'),
  "wider-sat-kept": ("sat to the wider question is taken for an answer", '    Right t | says "unsat" t -> Right t\n    _ -> Left "a wider', '    Right t -> Right t\n    _ -> Left "a wider'),
  "rate-of-the-other-case": ("a rate that depends on a case is the other case's", "y' <- inEachCase y act\n      build env \"ite\" [p, x', y']", "y' <- inEachCase y act\n      build env \"ite\" [p, y', x']"),
  "divided-upside-down": ("a division by a rate that depends on a case is one of the rate", 'inEachCase b \\n -> app "/" [a, n]', 'inEachCase b \\n -> app "/" [n, a]'),
  "one-field-for-all": ("every field read of a constructor that does not have it is one value", '("l4f" <> Text.pack (show at)) fsort\n    modify\' \\st -> st { opens = reverse leaves <> st.opens }', '"l4f" fsort\n    modify\' \\st -> st { opens = if at > 0 then st.opens else reverse leaves }'),
  "constructor-asked-once": ("whether a value holds one constructor is taken for whether it holds another", 'once ("is " <> c, [x])', 'once ("is", [x])'),
  "first-argument-only": ("terms with the same head and first argument are taken for one", "build env f xs = once (f, xs)", "build env f xs = once (f, take 1 xs)"),
  "name-for-another": ("a name in a large script stands for the last part of its term", "Atom (sortIs i), whole' i]", "Atom (sortIs i), out (last (parts i))]"),
  "second-value-forgotten": ("a floor that is said to be one number, and is another, is just that other", "sdClaims = clash <> claims", "sdClaims = drop (length clash) (clash <> claims)"),
  "function-value-forgotten": ("what is said of a function at numbers is dropped once it is put in", "if constant t then pure Nothing else", "if constant t || True then pure Nothing else"),
  "a-day-late": ("the date of a day number is the day after", "addDays (n - dayNumberFromDay start) start", "addDays (n + 1 - dayNumberFromDay start) start"),
  "day-for-month": ("the day and the month of a day number are exchanged", '(dayPart, \\(_, _, d) -> toInteger d), (monthPart, \\(_, m, _) -> toInteger m)', '(monthPart, \\(_, _, d) -> toInteger d), (dayPart, \\(_, m, _) -> toInteger m)'),
  "remainder-of-a-negative": ("what a negative number leaves when it is divided is negative", 'int (Known (n `mod` d))', 'int (Known (n `rem` d))'),
  "range-unsaid": ("a range that was read from the claims is not said again", "pure (said <> reverse floors', claims', others')", "pure (reverse floors', claims', others')"),
  "range-too-small": ("a number below another is read as 2 below it", "less = if strictly then 1 else 0", "less = if strictly then 2 else 0"),
  "range-of-the-denied": ("an order that is denied is read as if it were not", "if up == holds then ((a, na)", "if up then ((a, na)"),
  "range-of-a-negative": ("a number times a negative one has its range the wrong way round", "| otherwise = ((k *) <$> b, (k *) <$> a)", "| otherwise = ((k *) <$> a, (k *) <$> b)"),
  "case-missing": ("the last case of a quotient is left out", "[first' + 1 .. last']", "[first' + 1 .. last' - 1]"),
  "remainder-of-the-cases": ("what a quotient written as cases leaves is the number less the quotient", "timesSum (negate k) sq", "timesSum (-1) sq"),
  "equal-from-one-side": ("two numbers are equal if the first is not less", "lo == Just 0 && hi == Just 0 then Just True", "lo == Just 0 then Just True"),
  "value-without-its-sign": ("the value that a condition gives a number that is taken away has the wrong sign", "Just (x, negate (k * n))", "Just (x, negate n)"),
  "floor-towards-zero": ("the floor of a known negative number is the whole number above it", 'v <- int (Known (n `div` d))', 'v <- int (Known (n `quot` d))'),
  "everyday-unsat-kept": ("no answer among everyday values is taken for a proof", 'Right found | says "sat" found -> pure', 'Right found -> pure'),
}

X = "-XGHC2021 -XBlockArguments -XDefaultSignatures -XDeriveAnyClass -XDerivingStrategies -XDerivingVia -XDuplicateRecordFields -XNoFieldSelectors -XOverloadedRecordDot -XOverloadedStrings -XOverloadedLabels -XLambdaCase".split()

def build(o, name, text):
    d = o.work / name; shutil.rmtree(d, ignore_errors=True); (d / "L4/Prove").mkdir(parents=True)
    (d / "L4/Prove/Restate.hs").write_text(text)
    shutil.copy(pathlib.Path(__file__).with_name("Check.hs"), d / "Check.hs")
    shutil.copy(ROOT / "jl4-core/test/ProveRestateSpec.hs", d / "ProveRestateSpec.hs")
    (d / "Spec.hs").write_text("module Main where\nimport Test.Hspec\nimport qualified ProveRestateSpec\nmain :: IO ()\nmain = hspec ProveRestateSpec.spec\n")
    base = ["ghc", "-v0", "-O0", "-package-db", o.store, "-package-db", str(ROOT / "dist-newstyle/packagedb/ghc-9.10.3"), "-package", "jl4-core", "-package", "hspec", "-package", "process", "-package", "text", "-package", "containers", *X, f"-i{d}"]
    for main, out in (("Check.hs", "check"), ("Spec.hs", "spec")):
        p = subprocess.run(base + ["-outputdir", str(d / ("o-" + out)), str(d / main), "-o", str(d / out)], capture_output=True, text=True)
        if not (d / out).exists(): sys.exit(f"{name}: did not compile\n{p.stderr[:3000]}")
    return d

def shards(xs, n): return [xs[i::n] for i in range(n) if xs[i::n]]

def original(o, files):
    keep = o.work / "original.tsv"
    if keep.exists():
        got = dict(l.split("\t") for l in keep.read_text().splitlines())
        if set(got) == set(files): return got
    def one(f):
        out = subprocess.run([o.z3, "-smt2", f"-T:{o.seconds}", f], capture_output=True, text=True).stdout
        return f, out.split("\n", 1)[0]
    with cf.ThreadPoolExecutor(o.jobs) as ex: got = dict(ex.map(one, files))
    keep.write_text("".join(f"{f}\t{v}\n" for f, v in got.items())); return got

def judge(o, d, files, orig):
    with cf.ThreadPoolExecutor(o.jobs) as ex:
        outs = list(ex.map(lambda s: subprocess.run([str(d / "check"), o.z3, str(o.seconds), *s], capture_output=True, text=True), shards(files, o.jobs * 4)))
    if any(p.returncode for p in outs): sys.exit(f"{d.name}: check failed\n" + "".join(p.stderr for p in outs)[:2000])
    rows = [l.split("\t") for p in outs for l in p.stdout.splitlines()]
    (d / "rows.tsv").write_text("".join("\t".join(r + [orig[r[0]]]) + "\n" for r in rows))
    opposite = [r for r in rows if {r[2], orig[r[0]]} == {"sat", "unsat"} and (r[1] == "whole" or r[2] == ("sat" if r[1] == "everyday" else "unsat"))]
    model = [r for r in rows if r[2] == "sat" and r[1] != "wider" and r[3] not in ("sat", "unknown", "timeout")]
    t = subprocess.run([str(d / "spec")], capture_output=True, text=True)
    tally = collections.Counter((r[1], r[2] if not r[2].startswith("as written") else "as written", r[3] if not r[3].startswith(("unread", "error")) else r[3].split(":")[0]) for r in rows)
    return opposite, model, t.returncode != 0, tally

def main():
    a = argparse.ArgumentParser()
    a.add_argument("dirs", nargs="+"); a.add_argument("--z3", required=True); a.add_argument("--work", required=True, type=lambda p: pathlib.Path(p).resolve())
    a.add_argument("--only"); a.add_argument("--seconds", type=int, default=2); a.add_argument("--jobs", type=int, default=5)
    o = a.parse_args(); o.work.mkdir(parents=True, exist_ok=True)
    o.store = next(iter(glob.glob(os.path.expanduser("~/.cabal/store/ghc-9.10.3-*/package.db"))))
    text = SRC.read_text(); todo = {"unbroken": None, **{k: v for k, v in FAULTS.items() if not o.only or k in o.only.split(",")}}
    versions = {}
    for k, v in todo.items():
        versions[k] = text
        for was, now in zip(v[1::2], v[2::2]) if v else []:
            if text.count(was) != 1: sys.exit(f"{k}: its text occurs {text.count(was)} times in Restate.hs, not once")
            versions[k] = versions[k].replace(was, now)
    with cf.ThreadPoolExecutor(4) as ex: dirs = dict(zip(versions, ex.map(lambda kv: build(o, *kv), versions.items())))
    files = sorted(str(f) for d in o.dirs for f in pathlib.Path(d).resolve().rglob("*.smt2"))
    orig = original(o, files); print(len(files), "scripts; the original:", dict(collections.Counter(orig.values())), flush=True)
    missed = 0
    for k, d in dirs.items():
        t = time.time(); opp, mod, tests, tally = judge(o, d, files, orig)
        by = [f"opposite answers {len(opp)}"] * bool(opp) + [f"wrong model {len(mod)}"] * bool(mod) + ["unit tests"] * tests
        print(f"{k}: {'; '.join(by) or 'NOTHING'}  ({time.time() - t:.0f} s)", flush=True)
        if k == "unbroken":
            for x, n in sorted(tally.items()): print("   ", *x, n, sep="\t")
            if by: [print("   ", *r) for r in (opp + mod)[:20]]; sys.exit("the unbroken module fails a check")
        elif not by: missed += 1
    sys.exit(1 if missed else 0)
main()
