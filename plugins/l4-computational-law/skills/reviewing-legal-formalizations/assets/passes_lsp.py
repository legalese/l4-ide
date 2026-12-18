#!/usr/bin/env python3
"""Does this L4 file pass the language server's checks? One line per file, exit 1 if any file does not.

usage: python3 -I passes_lsp.py [--run] [--main] FILE.l4 ...
       python3 -I passes_lsp.py --selftest

Why this exists. `l4 check --json` reports "ok": true for a file that carries Warning
diagnostics (a non-exhaustive CONSIDER, a deprecated ASSUME) and its exit code is 0 for them
too, so "ok" and the exit code are not the question to ask. This script reads every
diagnostic's Severity and Code. A file PASSES when `l4 check` says ok, has no Error and no
Warning diagnostic, and (with --run) every #ASSERT is satisfied and none is refused.
`l4 check` runs the same checks as jl4-lsp, so a file that passes here shows no squiggles in
the editor except Information and Hint ones, which are listed and do not fail it.

--run   also run the file with `l4 run`: counts assertions satisfied, failed and refused.
        A refused assertion, and any Warning, fails the file; read why before you "fix" it.
--main  also check (and with --run, run) the file with a build of the `main` track, and fail
        if it differs. Give its path in $L4_MAIN, or have a build cached under
        ${XDG_CACHE_HOME:-~/.cache}/l4-main/<number>/l4 (the newest number is used). This
        script never downloads one: encoding-a-subject/assets/fetch-main-l4.sh does that.
        With no main build it says so and exits 2, so an unchecked target is never silent.

Standard library only. Run it with `python3 -I`.
"""
import json
import os
import re
import subprocess
import sys
import tempfile

MAX_LINES = 6


def parse_diagnostics(text):
    """Return [(severity, code, range, message)] from l4's diagnostic blocks."""
    out = []
    for m in re.finditer(r"^File:.*?(?=^File:|\Z)", text, re.M | re.S):
        blk = m.group(0)
        sev = re.search(r"Severity:\s+DiagnosticSeverity_(\w+)", blk)
        code = re.search(r"Code:\s+(\S+)", blk)
        rng = re.search(r"Range:\s+(\S+)", blk)
        msg = re.search(r"Message:\s*\n?(.*)", blk, re.S)
        out.append(
            (
                sev.group(1) if sev else "?",
                code.group(1) if code else "?",
                rng.group(1) if rng else "?",
                " ".join(msg.group(1).split())[:300] if msg else "",
            )
        )
    return out


def find_main():
    p = os.environ.get("L4_MAIN")
    if p:
        return p if os.access(p, os.X_OK) else None
    root = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"), "l4-main")
    try:
        nums = sorted((int(d) for d in os.listdir(root) if d.isdigit()), reverse=True)
    except OSError:
        return None
    for n in nums:
        cand = os.path.join(root, str(n), "l4")
        if os.access(cand, os.X_OK):
            return cand
    return None


def run(binary, args, cwd):
    try:
        p = subprocess.run([binary] + args, capture_output=True, text=True, cwd=cwd, timeout=300)
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, "could not run %s: %s" % (binary, e)
    return p, None


def log_notes(*texts):
    """Environment advice that l4 prints as `Warning | ...` log lines (not diagnostics), deduplicated."""
    seen = []
    for t in texts:
        for m in re.finditer(r"^Warning \| (.*)$", t or "", re.M):
            line = " ".join(m.group(1).split())[:160]
            if line not in seen:
                seen.append(line)
    return seen


def count_assertions(diags):
    """(satisfied, failed, refused). By diagnostic code where the build prints one; by message where it does not."""
    good = sum(1 for d in diags if d[1] == "eval/assertion-passed")
    bad = sum(1 for d in diags if d[1] == "eval/assertion-failed")
    ref = sum(1 for d in diags if d[1] == "eval/assertion-refused")
    if good + bad + ref == 0:  # older builds print `Code: <none>`; read the message, as check.sh does
        good = sum(1 for d in diags if d[3].startswith("assertion satisfied"))
        bad = sum(1 for d in diags if d[3].startswith(("assertion failed", "assertion could not be evaluated")))
        ref = sum(1 for d in diags if d[3].startswith("assertion refused"))
    return good, bad, ref


def judge(binary, path, do_run):
    """Return (passed, summary, details, notes) for one binary on one file."""
    path = os.path.abspath(path)
    cwd = os.path.dirname(path)
    p, err = run(binary, ["check", "--json", path], cwd)
    if err:
        return False, err, [], []
    notes = log_notes(p.stdout, p.stderr)
    try:
        env = json.loads(p.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        return False, "no JSON from `l4 check` (exit %s): %s" % (p.returncode, (p.stderr or p.stdout)[:200]), [], notes
    diags = []
    for s in env.get("diagnostics", []):
        diags.extend(parse_diagnostics(s) if "Severity:" in s else [("Info", "log", "-", " ".join(s.split())[:200])])
    nerr = sum(1 for d in diags if d[0] == "Error")
    nwarn = sum(1 for d in diags if d[0] == "Warning")
    ok = bool(env.get("ok")) and nerr == 0 and nwarn == 0
    summary = "check: ok=%s, %d error, %d warning" % (env.get("ok"), nerr, nwarn)
    details = [d for d in diags if d[0] in ("Error", "Warning")]
    if do_run and ok:
        p2, err2 = run(binary, ["run", path], cwd)
        if err2:
            return False, err2, details, notes
        notes += [n for n in log_notes(p2.stdout, p2.stderr) if n not in notes]
        rd = parse_diagnostics(p2.stdout + "\n" + p2.stderr)
        good, bad, ref = count_assertions(rd)
        other = [d for d in rd if d[0] in ("Error", "Warning") and not d[3].startswith("assertion ")]
        summary += "; run: %d satisfied, %d failed, %d refused" % (good, bad, ref)
        details += [d for d in rd if d[0] in ("Error", "Warning")]
        # Guard: a run that reports fewer results than the file has #ASSERT lines is not a pass.
        try:
            n_src = len(re.findall(r"^#ASSERT", open(path, encoding="utf-8").read(), re.M))
        except OSError:
            n_src = None
        if n_src is not None and good + bad + ref != n_src:
            details.append(("Error", "guard", "-", "the file has %d #ASSERT lines but the run reported %d results" % (n_src, good + bad + ref)))
            ok = False
        if bad or ref or other:
            ok = False
    return ok, summary, details, notes


def selftest():
    clean = "GIVEN x IS A NUMBER\nGIVETH A BOOLEAN\n`big` x MEANS x AT LEAST 10\n\n#ASSERT `big` 11\n#ASSERT NOT `big` 3\n"
    typeerr = "GIVEN x IS A NUMBER\nGIVETH A BOOLEAN\n`big` x MEANS x AT LEAST \"ten\"\n"
    warn = (
        "DECLARE Colour IS ONE OF Red, Green, Blue\n\n"
        "GIVEN c IS A Colour\nGIVETH A NUMBER\n`score` c MEANS\n  CONSIDER c\n  WHEN Red THEN 1\n  WHEN Green THEN 2\n"
    )
    wrong = "GIVEN x IS A NUMBER\nGIVETH A BOOLEAN\n`big` x MEANS x AT LEAST 10\n\n#ASSERT `big` 3\n"
    # (name, source, expected pass, text the summary must contain). The warning case must be a
    # WARNING and not an error, because `l4 check` reports ok=true for it: that is the point.
    cases = [
        ("clean", clean, True, "0 error, 0 warning"),
        ("type error", typeerr, False, "1 error"),
        ("warning only", warn, False, "ok=True, 0 error, 1 warning"),
        ("failed assertion", wrong, False, "1 failed"),
    ]
    bad = 0
    with tempfile.TemporaryDirectory() as d:
        for name, src, want, needle in cases:
            path = os.path.join(d, name.replace(" ", "_") + ".l4")
            open(path, "w", encoding="utf-8").write(src)
            ok, summ, _, _ = judge("l4", path, True)
            hit = needle in summ
            flag = "ok " if (ok == want and hit) else "BAD"
            if ok != want or not hit:
                bad += 1
            print("selftest %s %-17s pass=%s expected=%s  %s" % (flag, name, ok, want, summ))
    return 1 if bad else 0


def main(argv):
    if "--selftest" in argv:
        return selftest()
    do_run = "--run" in argv
    do_main = "--main" in argv
    files = [a for a in argv if not a.startswith("--")]
    if not files:
        print(__doc__)
        return 2
    main_bin = None
    if do_main:
        main_bin = find_main()
        if not main_bin:
            print("no main build found ($L4_MAIN, or ~/.cache/l4-main/<n>/l4): the main target is UNCHECKED", file=sys.stderr)
            return 2
    rc = 0
    for f in files:
        ok, summ, det, notes = judge("l4", f, do_run)
        line = "%s  %s  [%s]" % ("PASS" if ok else "FAIL", f, summ)
        if main_bin:
            ok2, summ2, det2, notes2 = judge(main_bin, f, do_run)
            notes += [n for n in notes2 if n not in notes]
            line += "  main: %s [%s]" % ("PASS" if ok2 else "FAIL", summ2)
            if ok2 != ok:
                line += "  READS DIFFERENTLY ON MAIN"
            ok = ok and ok2
            det = det + [("main-" + d[0],) + d[1:] for d in det2]
        print(line)
        for n in notes:
            print("    note (not counted): " + n)
        for sev, code, rng, msg in det[:MAX_LINES]:
            print("    %s %s %s: %s" % (sev, code, rng, msg[:200]))
        if len(det) > MAX_LINES:
            print("    ... and %d more (the first one or two usually cause the rest)" % (len(det) - MAX_LINES))
        if not ok:
            rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
