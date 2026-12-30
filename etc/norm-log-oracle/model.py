"""Contracts, traces and reads as data, and how they are written out as L4.

Written from the documentation only (doc/reference/regulative/*.md, specs/todo/NORM-LOG-SPEC.md,
specs/todo/UNTIL-SPEC.md); nothing here was derived from the implementation.

A contract is a tree of plain dicts, so that a case can be kept as JSON:

  {"t": "norm", "modal": "MUST|DO|MAY|SHANT", "party": "Alice", "act": "a0", "arg": None|int,
   "within": None|int, "hence": TREE, "lest": TREE, "guard": READ, ...}
  {"t": "term", "kind": "FULFILLED|BREACH", "by": "Bob"}
  {"t": "comp", "op": "RAND|ROR", "l": TREE, "r": TREE}
  {"t": "every", "kind": "barrier|fork", ...}     EVERY ... ONCE ALL HAVE, EVERY ... UPON EACH
  {"t": "until", "lines": [LINE, ...], "part": TREE, "hence": TREE}
  {"t": "ref", "name": "rec"}                     a rule of the case's "defs"

An ending LINE is {"kind": "act", "party", "act", "guard", "after", "within", "hence"},
{"kind": "exp_on", "on", "hence"}, {"kind": "exp_after", "n", "hence"} or
{"kind": "notice", "party", "act", "expr": "on|after", "cond", "withdraw", "hence"}.
"""
import datetime
import re

PARTIES = ["Alice", "Bob", "Carol"]
OBS = "Obs"
ACTIONS = ["a0", "a1", "a2", "a3"]
PAYACT = "pay"  # carries a NUMBER field
LOOK = "look1"


DATEBASE = None
RECORDS = False
MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]


def serial(x):
    """The day number DATE_SERIAL counts in (1 June 2026 is 740132), for an AS OF on a dated trace."""
    return str(DATEBASE.toordinal() - datetime.date(1, 1, 1).toordinal() + 365 + int(x))


def fnum(x):
    """Render a time: ints plain, halves as decimals; on a dated trace a whole day as a date."""
    if DATEBASE is not None and float(x) == int(x):
        d = DATEBASE + datetime.timedelta(days=int(x))
        return "(%s %d %d)" % (MONTHS[d.month - 1], d.day, d.year)
    if float(x) == int(x):
        return str(int(x))
    return repr(float(x))


def default_hence():
    return {"t": "term", "kind": "FULFILLED"}


def default_lest(modal):
    return {"t": "term", "kind": "FULFILLED" if modal == "MAY" else "BREACH"}


# ---------------------------------------------------------------- writing L4

def act_text(n):
    if n["arg"] is None:
        return n["act"]
    return "%s %d" % (n["act"], n["arg"])


HOIST = {}


def member_norm(e, party):
    """The norm one member of an EVERY stands for (used for sites and by the simulator)."""
    return {"t": "norm", "modal": e["modal"], "party": party, "act": e["act"], "arg": e.get("arg"),
            "within": e["within"], "id": 0, "mustnot": False,
            "hence": e["hence"] if e["kind"] == "fork" else {"t": "term", "kind": "FULFILLED"},
            "lest": e["lest"] if e["kind"] == "fork" else {"t": "term", "kind": "BREACH"},
            "hence_explicit": False, "lest_explicit": False}


def render_every_def(e):
    j = "UPON EACH" if e["kind"] == "fork" else "ONCE ALL HAVE" + (" WITHIN %d" % e["jwithin"] if e.get("jwithin") else "")
    return ("  EVERY p IN (LIST %s)\n    %s %s\n    WITHIN %d\n    %s\n    HENCE %s\n    LEST %s\n" % (
        ", ".join(e["members"]), e["modal"], e["act"], e["within"], j, _cont(e["hence"]), _cont(e["lest"])))


def render_line(ln):
    """One ending line (UNTIL-SPEC §1.1, §1.3, §1.6); a notice line comes with its WHEN and UNLESS lines under it."""
    k = ln.get("kind", "act")
    if k == "act":
        who = "ANY PARTY" if ln["party"] == "ANY" else "PARTY %s" % ln["party"]
        s = "UNTIL %s DOES %s" % (who, ln["act"])
        if ln.get("guard"):
            g = ln["guard"]
            s += " PROVIDED " + (("NOT (%s)" % render_read(g)) if g.get("neg") else render_read(g))
        if ln.get("after") is not None:
            s += " AFTER %d" % ln["after"]
        if ln.get("within") is not None:
            s += " WITHIN %d" % ln["within"]
    elif k == "exp_on":
        s = "EXPIRES ON %s" % fnum(ln["on"])
    elif k == "exp_after":
        s = "EXPIRES AFTER %d" % ln["n"]
    else:   # notice
        s = ("EXPIRES ON end" if ln["expr"] == "on" else "EXPIRES AFTER %d" % ln["n"])
    if ln.get("hence") and k != "notice":
        s += " HENCE " + _cont(ln["hence"])
    return s


def render_notice_subs(ln, ind):
    out = []
    arg = " end" if ln["expr"] == "on" else ""
    s = "%sWHEN PARTY %s DOES %s%s" % (ind, ln["party"], ln["act"], arg)
    c = ln.get("cond")
    if c is not None:
        s += " PROVIDED end AT LEAST " + (("(THE TIME OF THE ACTION PLUS %d)" % c["gap"]) if "gap" in c else "%d" % c["abs"])
    out.append(s)
    w = ln.get("withdraw")
    if w:
        out.append("%sUNLESS PARTY %s DOES %s end WITHIN %d" % (ind, w["party"], w["act"], w["within"]))
    if ln.get("hence"):
        out.append("%sHENCE %s" % (ind, _cont(ln["hence"])))
    return out


def render_until_def(e):
    """An UNTIL / EXPIRES part as a rule of its own (UNTIL-SPEC.md §2.1, §1.5): the ending lines, the part in brackets under them, then the HENCE."""
    out = []
    for ln in e["lines"]:
        out.append("  " + render_line(ln))
        if ln.get("kind") == "notice":
            out += render_notice_subs(ln, "    ")
    out.append("      (%s)" % render_expr(e["part"]) if any(l.get("kind") == "notice" for l in e["lines"]) else "    (%s)" % render_expr(e["part"]))
    if e.get("hence"):
        out.append("  HENCE " + _cont(e["hence"]))
    return "\n".join(out) + "\n"


def render_expr(e):
    if e["t"] == "until" and e.get("short"):
        return "(%s)" % render_expr(dict(e["part"], until_inline=e["lines"][0]))
    if e["t"] == "until":
        if id(e) not in HOIST:
            HOIST[id(e)] = ("un%d" % (len(HOIST) + 1), e)
        return HOIST[id(e)][0]
    if e["t"] == "every":
        if id(e) not in HOIST:
            HOIST[id(e)] = ("ev%d" % (len(HOIST) + 1), e)
        return HOIST[id(e)][0]
    if e["t"] == "ref":
        return e["name"]
    if e["t"] == "term":
        return e["kind"] + (" BY %s" % e["by"] if e.get("by") else "")
    if e["t"] == "comp":
        return "(%s) %s (%s)" % (render_expr(e["l"]), e["op"], render_expr(e["r"]))
    if e["t"] != "norm":
        raise ValueError(e)
    n = e
    s = "PARTY %s %s %s" % (n["party"], "MUST NOT" if n["modal"] == "SHANT" and n.get("mustnot") else n["modal"], act_text(n))
    if n.get("guard"):
        s += " PROVIDED " + (("NOT (%s)" % render_read(n["guard"])) if n["guard"].get("neg") else render_read(n["guard"]))
    if n["within"] is not None:
        s += " WITHIN %d" % n["within"]
    if n.get("until_inline"):
        s += " " + render_line(n["until_inline"])
    dh = n["hence"] == default_hence()
    dl = n["lest"] == default_lest(n["modal"])
    if not dh or n.get("hence_explicit"):
        s += " HENCE " + _cont(n["hence"])
    if not dl or n.get("lest_explicit"):
        s += " LEST " + _cont(n["lest"])
    return s


def _cont(e):
    if e["t"] == "term":
        return render_expr(e)
    if e["t"] in ("ref", "every"):
        return render_expr(e)
    return "(%s)" % render_expr(e)


def render_event(ev):
    if ev["k"] == "wait":
        return "WAITUNTIL %s" % fnum(ev["t"])
    a = ev["a"] if ev["arg"] is None else "%s %d" % (ev["a"], ev["arg"])
    return "PARTY %s DOES %s AT %s" % (ev["p"], a, fnum(ev["t"]))


READ_WORDS = ["OUTSTANDING", "PERFORMED", "EVER FAILED", "UNCURED", "REPAIRED",
              "EXERCISED", "LAPSED", "VIOLATED", "KEPT"]
WORD_MODAL = {
    "OUTSTANDING": ("MUST", "MAY", "SHANT"),
    "PERFORMED": ("MUST",), "EVER FAILED": ("MUST",), "UNCURED": ("MUST",), "REPAIRED": ("MUST",),
    "EXERCISED": ("MAY",), "LAPSED": ("MAY",),
    "VIOLATED": ("SHANT",), "KEPT": ("SHANT",),
}


def has_field(action):
    return action in (PAYACT, "notice", "withdraw")


def render_pattern(p):
    a = p["action"] + (" _" if has_field(p["action"]) else "")
    s = "(PARTY %s %s %s" % (p["bearer"], p["modal"], a)
    if p.get("under"):
        s += " UNDER " + p["under"]
    return s + ")"


def render_read(pr):
    s = "%s %s" % (pr["word"], render_pattern(pr["pat"]))
    if pr.get("asof") is not None:
        s += " AS OF %s" % (serial(pr["asof"]) if DATEBASE is not None else fnum(pr["asof"]))
    return s


def person_decls():
    """The parties: names, or (family `records`) a record with a name, each party a definition of that name."""
    if not RECORDS:
        return "DECLARE Person IS ONE OF %s, %s\n" % (", ".join(PARTIES), OBS)
    return "DECLARE Person HAS name IS A STRING\n" + "".join('%s MEANS Person "%s"\n' % (p, p) for p in PARTIES + [OBS])


def action_decls():
    return (person_decls() +
            "DECLARE Action IS ONE OF\n  %s\n  %s HAS amount IS A NUMBER\n  %s\n  notice HAS `last day` IS A NUMBER\n  withdraw HAS `day it named` IS A NUMBER\n  warn\n" % (
                "\n  ".join(ACTIONS), PAYACT, LOOK))


def render_case(case):
    """Return the .l4 source for a case: one directive per probe."""
    global DATEBASE, RECORDS
    DATEBASE = datetime.date(*map(int, case["dates"].split("-"))) if case.get("dates") else None
    RECORDS = bool(case.get("records"))
    try:
        return _render_case(case)
    finally:
        DATEBASE = None
        RECORDS = False


def _render_case(case):
    HOIST.clear()
    out = [("IMPORT daydate\n\n" if case.get("dates") else "") + action_decls()]
    body_txt = [(nm, render_expr(body)) for nm, body in case.get("defs", {}).items()]
    cc_txt = render_expr(case["contract"])
    for nm, t in body_txt:
        out.append("GIVETH A DEONTIC Person Action\n%s MEANS\n  %s\n" % (nm, t))
    done = set()
    while True:     # every nodes may contain further every nodes in their continuations
        todo = [(k, v) for k, v in list(HOIST.items()) if k not in done]
        if not todo:
            break
        for k, (nm, e) in todo:
            done.add(k)
            if e["t"] == "until":
                out.append("GIVETH A DEONTIC Person Action\n%s MEANS\n%s" % (nm, render_until_def(e)))
                continue
            txt = render_every_def(e)
            out.append("GIVETH A DEONTIC Person Action\n%s MEANS\n%s" % (nm, txt))
    out.append("GIVETH A DEONTIC Person Action\ncc MEANS\n  %s\n" % cc_txt)
    events = case["events"]
    for i, pr in enumerate(case["probes"]):
        guard_txt = "" if pr["word"] == "NONE" else " PROVIDED %s" % render_read(pr)
        out.append("GIVETH A DEONTIC Person Action\np%d MEANS\n  (cc) RAND (PARTY %s MAY %s%s)\n" % (
            i, OBS, LOOK, guard_txt))
        k = pr["k"]
        lines = [render_event(e) for e in events[:k]]
        tp = probe_time(case, pr)
        lines.append("PARTY %s DOES %s AT %s" % (OBS, LOOK, fnum(tp)))
        out.append("#TRACE p%d AT %s WITH\n  %s\n" % (i, fnum(0), "\n  ".join(lines)))
    return "\n".join(out)


def clock_after(events, k):
    t = 0
    for e in events[:k]:
        t = max(t, e["t"])
    return t


def probe_time(case, pr):
    return clock_after(case["events"], pr["k"]) + pr["delta"]


# ---------------------------------------------------------------- reading the short forms that regressions/*.json uses

def complete(e):
    """A contract tree with the fields that a hand-written file may leave out: no HENCE is FULFILLED, no LEST is BREACH (FULFILLED after a MAY)."""
    e = dict(e)
    if e["t"] == "norm":
        for key, value in (("arg", None), ("within", None), ("guard", None), ("id", 0), ("mustnot", False), ("hence_explicit", False), ("lest_explicit", False),
                           ("hence", default_hence()), ("lest", default_lest(e["modal"]))):
            e.setdefault(key, value)
        if e["guard"]:
            e["guard"] = dict(parse_read(e["guard"]["read"]), neg=e["guard"].get("neg", False))
    if e["t"] == "every":
        for key, value in (("arg", None), ("id", 0), ("hence", default_hence()), ("lest", default_lest(e["modal"]))):
            e.setdefault(key, value)
    if e["t"] == "until":
        e.setdefault("hence", None)
        e["lines"] = [_complete_line(ln) for ln in e["lines"]]
    for key in ("hence", "lest", "l", "r", "part"):
        if e.get(key):
            e[key] = complete(e[key])
    return e


def _complete_line(ln):
    ln = dict({"guard": None, "hence": None}, **ln)
    if ln["kind"] == "notice":
        ln = dict({"cond": None, "withdraw": None, "expr": "on"}, **ln)
    if ln["guard"]:
        ln["guard"] = dict(parse_read(ln["guard"]["read"]), neg=ln["guard"].get("neg", False))
    if ln["hence"]:
        ln["hence"] = complete(ln["hence"])
    return ln


def _time(s):
    return float(s) if "." in s else int(s)


def parse_event(text):
    """`PARTY Bob DOES pay 7 AT 3` or `WAITUNTIL 5`, as render_event writes it."""
    m = re.match(r"WAITUNTIL ([\d.]+)$", text)
    if m:
        ev = {"k": "wait", "t": _time(m.group(1))}
    else:
        m = re.match(r"PARTY (\w+) DOES (\w+)(?: (\d+))? AT ([\d.]+)$", text)
        if not m:
            raise ValueError("not an event: %r" % text)
        ev = {"k": "act", "p": m.group(1), "a": m.group(2), "arg": None if m.group(3) is None else int(m.group(3)), "t": _time(m.group(4))}
    if render_event(ev) != text:
        raise ValueError("event %r would be written %r" % (text, render_event(ev)))
    return ev


def parse_read(text):
    """`OUTSTANDING (PARTY _ MUST a1 UNDER HENCE) AS OF 6`, as render_read writes it."""
    m = re.match(r"(%s) \(PARTY (\w+) (MUST|MAY|SHANT) (\w+)(?: _)?(?: UNDER (HENCE|LEST))?\)(?: AS OF ([\d.]+))?$" % "|".join(READ_WORDS), text)
    if not m:
        raise ValueError("not a read: %r" % text)
    pr = {"word": m.group(1), "pat": {"bearer": m.group(2), "modal": m.group(3), "action": m.group(4), "under": m.group(5)},
          "asof": None if m.group(6) is None else _time(m.group(6))}
    if render_read(pr) != text:
        raise ValueError("read %r would be written %r" % (text, render_read(pr)))
    return pr


# ---------------------------------------------------------------- the norms a contract can arm

def sites(e, acc=None, defs=None, seen=None):
    """Every norm written in the contract, in the order of the text."""
    if acc is None:
        acc = []
    if seen is None:
        seen = set()
    defs = defs or {}
    if e["t"] == "ref":
        if e["name"] not in seen:
            seen.add(e["name"])
            sites(defs[e["name"]], acc, defs, seen)
    elif e["t"] == "until":
        sites(e["part"], acc, defs, seen)
        for ln in e["lines"]:
            if ln.get("hence"):
                sites(ln["hence"], acc, defs, seen)
        if e.get("hence"):
            sites(e["hence"], acc, defs, seen)
    elif e["t"] == "every":
        for mb in e["members"]:
            acc.append(member_norm(e, mb))
        sites(e["hence"], acc, defs, seen)
        sites(e["lest"], acc, defs, seen)
    elif e["t"] == "norm":
        acc.append(e)
        sites(e["hence"], acc, defs, seen)
        sites(e["lest"], acc, defs, seen)
    elif e["t"] == "comp":
        sites(e["l"], acc, defs, seen)
        sites(e["r"], acc, defs, seen)
    return acc
