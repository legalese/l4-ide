"""The families of contracts: from a family, a seed and the family's settings in families.json
to a case (a contract, a trace and reads).

Written from UNTIL-SPEC.md, NORM-LOG-SPEC.md, the pages in doc/reference/regulative/ and the
example files only.  The same (family, seed) always gives the same contract and trace.  The
reads are aimed with the oracle (snapshots below), so a change to the oracle may move them.

Times are whole days, and a read is put at an event or a whole day after it, except in the
families `breached-first`, `until`, `until-remedy` and `until-choice`, which also read half a
day after: the specification says that a whole last day counts, and says nothing of a part of one.
"""
import json
import random

import model as m
import sim

A, B, C = "Alice", "Bob", "Carol"
PS = [A, B, C]
ENDACT = "a3"


def norm(rng, modal, party, act, within, hence=None, lest=None, arg=None):
    return {"t": "norm", "modal": modal, "party": party, "act": act, "arg": arg, "within": within, "id": 0,
            "mustnot": rng.random() < 0.5, "hence": hence or m.default_hence(), "lest": lest or m.default_lest(modal),
            "hence_explicit": False, "lest_explicit": False}


# ------------------------------------------------------------------ reads

def unused_draws(rng):
    """Draws whose results are not used: they keep every seed on the contract it gave in the runs whose figures README.md quotes."""
    rng.sample(m.PARTIES, k=rng.choice([2, 3]))
    rng.choice([2, 3, 4])
    rng.random()


def snapshots(contract, events, defs=None):
    """The norms armed after each prefix of the trace, from the oracle (used only to aim reads at something that is there)."""
    st = sim.initial_state(contract, defs)
    snaps = {0: [(n.modal, n.party, n.act, n.origin, n.oa, n.fobs, n.feff) for n in st.norms if not n.probe]}
    for k, ev in enumerate(events, 1):
        sim.process(st, ev)
        snaps[k] = [(n.modal, n.party, n.act, n.origin, n.oa, n.fobs, n.feff) for n in st.norms if not n.probe]
    return snaps


def gen_probes(rng, contract, events, nprobe, defs=None, p_half=0.8, dval=0.5):
    """nprobe different reads, each put after a prefix of the trace, at the last event's instant or dval later."""
    ss = m.sites(contract, defs=defs)
    snaps = snapshots(contract, events, defs)
    probes = []
    seen = set()
    n = len(events)
    tries = 0
    while len(probes) < nprobe and tries < nprobe * 8:
        tries += 1
        k = rng.choice(range(0, n + 1)) if rng.random() < 0.9 else n
        tk = m.clock_after(events, k)
        inst = snaps[k]
        interesting = []
        if inst and rng.random() < 0.65:
            md, party, act, origin, oa, fobs, feff = rng.choice(inst)
            modal = "MUST" if md in ("MUST", "DO") else md
            interesting = [x for x in (oa, fobs, feff) if x is not None]
            under = origin if (origin != "ROOT" and rng.random() < 0.4) else rng.choice([None, None, None, "LEST", "HENCE"])
        else:
            s = rng.choice(ss)
            modal = "MUST" if s["modal"] in ("MUST", "DO") else s["modal"]
            party, act = s["party"], s["act"]
            under = rng.choice([None, None, None, "LEST", "HENCE"])
        r = rng.random()
        bearer = "_" if r < 0.45 else (party if r < 0.9 else rng.choice(m.PARTIES))
        words = [w for w in m.READ_WORDS if modal in m.WORD_MODAL[w]]
        word = rng.choice(words)
        delta = dval if rng.random() < p_half else 0
        tp = tk + delta
        r = rng.random()
        if r < 0.40:
            asof = None
        elif r < 0.90:
            stamps = sorted(set([0] + [e["t"] for e in events[:k]]))
            if interesting and rng.random() < 0.6:
                base = rng.choice(interesting)
                asof = max(0, min(tk, base + rng.choice([-1, 0, 0, 1])))
                asof = int(asof) if float(asof) == int(asof) else asof
            else:
                asof = rng.choice(stamps) if rng.random() < 0.7 else rng.randint(0, max(0, int(tk)))
        elif r < 0.95:
            asof = tp
        else:
            asof = tp + rng.choice([1, 2])  # in the future: must be refused
        pat = {"bearer": bearer, "modal": modal, "action": act, "under": under}
        pr = {"k": k, "delta": delta, "word": word, "pat": pat, "asof": asof}
        key = json.dumps(pr, sort_keys=True)
        if key in seen:
            continue
        seen.add(key)
        probes.append(pr)
    probes.sort(key=lambda p: (p["k"], p["delta"]))
    return probes


class K:
    def __init__(self, seed):
        self.rng = random.Random(seed)
        self.ri = self.rng.randint
        self.ch = self.rng.choice

    def pick(self, p):
        return self.rng.random() < p

    def N(self, modal, party, a, w, hence=None, lest=None, arg=None):
        return norm(self.rng, modal, party, a, w, hence=hence, lest=lest, arg=arg)

    def R(self, l, r):
        return {"t": "comp", "op": "RAND", "l": l, "r": r}

    def O(self, l, r):
        return {"t": "comp", "op": "ROR", "l": l, "r": r}

    def sw(self, l, r, p=0.5):
        return (r, l) if self.pick(p) else (l, r)

    def act(self, p, a, t, arg=None):
        return {"k": "act", "p": p, "a": a, "arg": arg, "t": max(0, t)}

    def wait(self, t):
        return {"k": "wait", "t": t}

    def after(self, acts=("a2", "a1")):
        """What follows an ending: nothing, a duty, or a duty with a remedy."""
        r = self.rng.random()
        if r < 0.3:
            return None
        a = self.ch(list(acts))
        if r < 0.65:
            return self.N("MUST", self.ch(PS), a, self.ri(2, 5))
        return self.N("MUST", self.ch(PS), a, self.ri(2, 5), lest=self.N("MUST", self.ch(PS), "a1" if a != "a1" else "a0", self.ri(2, 3)))

    def guard(self, targets, asofmax=3):
        t = self.ch(targets)
        modal = "MUST" if t["modal"] in ("MUST", "DO") else t["modal"]
        words = [w for w in m.READ_WORDS if modal in m.WORD_MODAL[w]]
        r = self.rng.random()
        bearer = "_" if r < 0.5 else (t["party"] if r < 0.9 else self.ch(PS))
        return {"word": self.ch(words), "asof": self.ch([None, None, None, 0, self.ri(0, asofmax)]), "neg": self.pick(0.1),
                "pat": {"bearer": bearer, "modal": modal, "action": t["act"], "under": self.ch([None, None, None, "LEST", "HENCE"])}}

    def tail(self, events, L, p=0.9, extra=3):
        """Make sure an event comes after the last day (the ending shows with the first later event)."""
        if events and self.pick(p) and max(e["t"] for e in events) <= L:
            events.append(self.wait(L + 1 + self.ri(0, extra)) if self.pick(0.5) else self.act(self.ch(PS), self.ch(["a0", "a1", "a2"]), L + 1 + self.ri(0, extra)))
        return events

    def evs(self, ss, L, extra=(), n=None, spice=0.25, fixed=()):
        """Events on whole days, round the last day L and the extra times, acts matching the sites, some from the wrong party or the wrong act."""
        n = n or self.ri(3, 8)
        pool = list(range(0, L + 4)) + [L, L, L + 1, L + 1, max(0, L - 1)] + [x for x in extra for _ in (0, 1)] + [x + 1 for x in extra if x is not None]
        pool = [x for x in pool if x is not None and x >= 0]
        times = sorted(self.ch(pool) for _ in range(n))
        evs = []
        for t in times:
            if self.pick(0.1):
                evs.append(self.wait(t))
                continue
            s = self.ch(ss) if ss else None
            if s is None:
                evs.append(self.act(self.ch(PS), self.ch(["a0", "a1", "a2"]), t))
                continue
            party, a = s["party"], s["act"]
            r = self.rng.random()
            if r < spice * 0.5:
                party = self.ch(PS)
            elif r < spice:
                a = self.ch(["a0", "a1", "a2"])
            evs.append(self.act(party, a, t, s.get("arg") if a == s["act"] else None))
        evs += list(fixed)
        evs.sort(key=lambda e: e["t"])
        return evs


def probes(k, contract, events, defs, nprobe, dval=1, p_half=0.5):
    unused_draws(k.rng)
    return gen_probes(k.rng, contract, events, nprobe, defs=defs, p_half=p_half, dval=dval)


def case(seed, contract, events, defs, nprobe, k, dval=1, p_half=0.5, tag=""):
    pr = probes(k, contract, events, defs, nprobe, dval=dval, p_half=p_half)
    out = {"id": "c%05d" % seed, "seed": seed, "contract": contract, "events": events, "probes": pr, "shape": tag}
    if defs:
        out["defs"] = defs
    return out


def exp_line(k, L, how=None, hence=None):
    if how is None:
        how = k.ch(["on", "on", "after"])
    if how == "on":
        return {"kind": "exp_on", "on": L, "hence": hence}
    return {"kind": "exp_after", "n": L, "hence": hence}      # a part that begins at 0: the same day


def wrel(k, L, lo=None, undated=0.15):
    """A deadline measured round the last day: before, on, after, or none."""
    if k.pick(undated):
        return None
    return max(1, L + k.ch([-3, -2, -1, 0, 0, 1, 2, 4]))


# ------------------------------------------------------------------ family `last-day`: EXPIRES ON, EXPIRES AFTER

def last_day_case(seed, shape, nprobe):
    k = K(seed)
    ri = k.ri
    L = ri(3, 11)
    defs = {}
    lines = None
    hence = None
    extra = []
    if shape == "e1":          # one duty, due round the last day or never, with a remedy of one of five kinds
        w = wrel(k, L)
        rk = k.ch(["none", "dated_in", "dated_out", "undated", "claim", "ban"])
        rem = None
        if rk == "dated_in":
            rem = k.N("MUST", A, "a1", ri(1, 3))
        elif rk == "dated_out":
            rem = k.N("MUST", A, "a1", L + ri(2, 5))
        elif rk == "undated":
            rem = k.N("MUST", A, "a1", None)
        elif rk == "claim":
            rem = k.N("MAY", A, "a1", ri(2, 5), hence=k.N("MUST", B, "a2", ri(2, 4)))
        elif rk == "ban":
            rem = k.N("SHANT", A, "a1", ri(2, 6))
        part = k.N("MUST", B, "a0", w, lest=rem)
        if w:
            extra = [w]
    elif shape == "e2":        # a RAND of mixed things: duties due before, on and after the last day or never, bans, permissions
        comps = []
        acts = ["a0", "a1", "a2"]
        for i in range(ri(2, 4)):
            kind = k.ch(["duty", "duty", "ban", "may"])
            party, a = k.ch(PS), acts[i % 3]
            if kind == "duty":
                comps.append(k.N("MUST", party, a, wrel(k, L, undated=0.3), lest=k.N("MUST", k.ch(PS), "a1", ri(1, 3)) if k.pick(0.3) else None))
            elif kind == "ban":
                comps.append(k.N("SHANT", party, a, wrel(k, L, undated=0.3), hence=k.N("MUST", k.ch(PS), "a2", ri(1, 3)) if k.pick(0.25) else None))
            else:
                comps.append(k.N("MAY", party, a, wrel(k, L, undated=0.4)))
        part = comps[0]
        for c in comps[1:]:
            part = k.R(*k.sw(part, c))
        extra = [c["within"] for c in comps if c["within"]]
    elif shape == "e3":        # a chain: what follows a duty that is done, dated or not, round the last day
        y = k.N("MUST", k.ch(PS), "a1", wrel(k, L, undated=0.3), lest=k.N("MUST", A, "a2", ri(1, 3)) if k.pick(0.3) else None)
        x = k.N("MUST", B, "a0", ri(1, max(1, L - 1)), hence=y)
        part = x
        if k.pick(0.4):
            part = k.R(*k.sw(x, k.N("MUST", C, "a2", wrel(k, L, undated=0.3))))
        extra = [x["within"], y["within"]]
        extra = [e for e in extra if e]
    elif shape == "e4":        # an ROR with an undated side
        x = k.N("MUST", A, "a0", wrel(k, L, undated=0.5))
        y = k.N("MUST", B, "a1", wrel(k, L, undated=0.35))
        if x["within"] is None and y["within"] is None and k.pick(0.7):
            y["within"] = L + ri(1, 4)
        part = k.O(*k.sw(x, y))
        if k.pick(0.35):
            part = k.R(*k.sw(part, k.N("MUST", C, "a2", wrel(k, L, undated=0.3))))
        extra = [t["within"] for t in (x, y) if t["within"]]
    elif shape == "e5":        # the part begins late (a duty done at s leads to it), the last day fixed or counted from the start
        s = ri(0, 6)
        how = k.ch(["on", "on", "after"])
        Lx = s + k.ch([-3, -2, -1, 0, 1, 2, 4, 6]) if how == "on" else ri(1, 6)
        Lx = max(0, Lx)
        Lr = max(Lx - s, 1) if how == "on" else max(Lx, 1)
        inner = k.R(k.N("MUST", B, "a0", wrel(k, Lr, undated=0.3)), k.N("MUST", C, "a1", wrel(k, Lr, undated=0.2)))
        fol = k.after()
        node = {"t": "until", "lines": [exp_line(k, Lx, how)], "part": inner, "hence": fol}
        root = k.N("MUST", A, "a2", ri(max(s, 1), max(s, 1) + 2), hence=node)
        events = k.evs(m.sites(root), max(Lx, s) + 1, extra=[s], fixed=[k.act(A, "a2", s)])
        events = k.tail(events, max(Lx, s) + (Lx if how == "after" else 0), extra=4)
        return case(seed, root, events, defs, nprobe, k, tag=shape)
    elif shape == "e6":        # a failure before the last day, and what it leaves owing
        x = k.N("MUST", B, "a0", ri(1, max(1, L - 1)))
        r2 = k.ch(["chain", "ban", "claim", "undated"])
        if r2 == "chain":
            x["lest"] = k.N("MUST", B, "a1", ri(1, 4), hence=k.N("MUST", B, "a2", wrel(k, L, undated=0.3)), lest=k.N("MUST", A, "a2", ri(1, 3)) if k.pick(0.5) else None)
        elif r2 == "ban":
            x["lest"] = k.N("SHANT", B, "a1", ri(2, 6), lest=k.N("MUST", A, "a2", ri(1, 3)) if k.pick(0.5) else None)
        elif r2 == "claim":
            x["lest"] = k.N("MAY", A, "a1", ri(2, 5), hence=k.N("MUST", B, "a2", ri(1, 4)))
        else:
            x["lest"] = k.N("MUST", B, "a1", None, hence=k.N("MUST", B, "a2", ri(1, 3)))
        y = k.N("MUST", C, "a2", wrel(k, L, undated=0.3))
        part = k.R(*k.sw(x, y)) if k.pick(0.6) else x
        extra = [x["within"]]
    elif shape == "e7":        # a group
        w = ri(1, max(1, L + 1))
        hence = k.N("MUST", A, "a2", ri(1, 4)) if k.pick(0.5) else None
        lest = k.N("MUST", B, "a2", ri(1, 4)) if k.pick(0.5) else {"t": "term", "kind": "BREACH"}
        ev_ = {"t": "every", "kind": k.ch(["barrier", "fork"]), "modal": "MUST", "act": "a1", "arg": None, "within": w, "members": [B, C],
               "hence": hence or {"t": "term", "kind": "FULFILLED"}, "lest": lest, "id": 0}
        if ev_["kind"] == "barrier" and w >= 2 and k.pick(0.4):
            ev_["jwithin"] = ri(1, w - 1)
        part = ev_
        extra = [w]
    elif shape == "e8":        # the term may expire and be cancelled: whichever comes first
        x = k.N("MUST", B, "a0", wrel(k, L, undated=0.4), lest=k.N("MUST", A, "a1", ri(1, 3)) if k.pick(0.4) else None)
        y = k.N("SHANT", A, "a2", wrel(k, L, undated=0.5))
        part = k.R(*k.sw(x, y))
        line1 = exp_line(k, L, hence=k.after())
        who = k.ch([A, B, C, "ANY"])
        line2 = {"kind": "act", "party": who, "act": ENDACT, "guard": None, "hence": k.after()}
        lines = [line1, line2] if k.pick(0.5) else [line2, line1]
        extra = [L]
    else:                       # e9: nothing follows, and the last day: a part in which all is done is FULFILLED at once; a part with a fixed day beside a clause
        x = k.N("MUST", B, "a0", ri(1, max(1, L - 1)))
        y = k.N("MUST", A, "a1", ri(1, max(1, L - 1)))
        part = k.R(x, y) if k.pick(0.5) else x
        extra = [x["within"]]
        beside = k.N("SHANT", C, "a2", wrel(k, L, undated=0.5))
    if lines is None:
        lines = [exp_line(k, L)]
        hence = k.after()
        if shape == "e9":
            hence = None if k.pick(0.5) else hence
    node = {"t": "until", "lines": lines, "part": part, "hence": hence if len(lines) == 1 else None}
    contract = node
    if shape == "e9":
        contract = k.R(*k.sw(node, beside))
    elif k.pick(0.15):
        contract = k.R(*k.sw(node, k.N("SHANT", C, "a2", ri(2, L + 3))))
    ss = m.sites(contract)
    fixed = []
    if any(l.get("kind") == "act" for l in lines):
        who = [l for l in lines if l.get("kind") == "act"][0]["party"]
        te = k.ch([max(0, L - 2), L - 1, L, L, L + 1]) if k.pick(0.5) else ri(0, L + 2)
        fixed = [k.act(who if who != "ANY" else k.ch(PS), ENDACT, max(0, te))] if k.pick(0.7) else []
    events = k.evs(ss, L, extra=extra, fixed=fixed)
    events = k.tail(events, L)
    return case(seed, contract, events, defs, nprobe, k, tag=shape)


# ------------------------------------------------------------------ family `notice` (UNTIL-SPEC §6.2, §6.3)

def rec_def(k, who=A, w=3, lest=None):
    return {"t": "norm", "modal": "MUST", "party": who, "act": "a0", "arg": None, "within": w, "id": 0, "mustnot": False,
            "hence": {"t": "ref", "name": "rec"}, "lest": lest or {"t": "term", "kind": "BREACH"}, "hence_explicit": True, "lest_explicit": False}


def notice_case(seed, shape, nprobe):
    k = K(seed)
    ri = k.ri
    defs = {}
    gap = ri(2, 5)
    expr = "on"
    nline = {"kind": "notice", "party": B, "act": "notice", "cond": k.ch([{"gap": gap}, {"gap": gap}, {"abs": ri(2, 8)}, None]), "expr": "on",
             "withdraw": None, "hence": None}
    wd = {"party": B, "act": "withdraw", "within": ri(1, 4)}
    contract = None
    ev = []
    t = 0
    notices = []          # (time, day)

    def give(tm, day=None):
        d = day if day is not None else tm + gap + k.ch([-2, -1, 0, 0, 0, 1, 2, 4])
        ev.append(k.act(B, "notice", tm, d))
        notices.append((tm, d))
        return d

    def part_rec():
        defs["rec"] = rec_def(k, k.ch([A, B, C]), ri(2, 4), lest=k.N("MUST", k.ch(PS), "a1", ri(1, 3)) if k.pick(0.4) else None)
        return {"t": "ref", "name": "rec"}

    def part_fin():
        x = k.N("MUST", A, "a0", ri(2, 12), lest=k.N("MUST", B, "a1", ri(1, 4)) if k.pick(0.4) else None)
        y = k.N("MUST", C, "a2", ri(4, 14) if k.pick(0.8) else None)
        return k.R(*k.sw(x, y)) if k.pick(0.7) else x

    part = part_rec() if shape in ("n1", "n2", "n3", "n4", "n6", "n8") and k.pick(0.7) else part_fin()
    lines = [nline]
    fol = k.after()
    beside = None
    if shape == "n1":          # one notice: meets the condition or not, names a day past or not
        tm = ri(0, 6)
        give(tm)
        if k.pick(0.3):
            give(tm + ri(1, 5))
    elif shape == "n2":        # several notices: earliest day; same day: first given; a later day does not put the end off
        tm = ri(0, 3)
        d1 = tm + gap + ri(0, 5)
        give(tm, d1)
        for _ in range(ri(1, 3)):
            tm = tm + ri(0, 3)
            give(tm, k.ch([d1, d1 + ri(1, 4), max(tm, d1 - ri(1, 3)), tm + gap + ri(0, 6)]))
    elif shape == "n3":        # withdrawal: in time, too late, naming no notice's day, after the last day, one of two for the same day
        nline["withdraw"] = wd
        tm = ri(0, 4)
        d1 = give(tm)
        if k.pick(0.35):
            give(tm + ri(0, 2), d1)
        for _ in range(ri(1, 3)):
            tw = k.ch([tm + wd["within"] - 1, tm + wd["within"], tm + wd["within"], tm + wd["within"] + 1, tm + ri(0, 3), d1, d1 + 1, d1 + 2]) if k.pick(0.8) else ri(0, d1 + 3)
            dn = d1 if k.pick(0.75) else d1 + k.ch([-1, 1])
            ev.append(k.act(wd["party"] if k.pick(0.9) else k.ch(PS), "withdraw", max(0, tw), dn))
        if k.pick(0.35):
            tm2 = tm + ri(1, 8)
            give(tm2)
    elif shape == "n4":        # an ending in the same heading before the last day, and what follows each
        nline["hence"] = k.after()
        l2 = {"kind": "act", "party": k.ch([A, B, C, "ANY"]), "act": ENDACT, "guard": None, "hence": k.after()}
        lines = [nline, l2] if k.pick(0.5) else [l2, nline]
        tm = ri(0, 4)
        d1 = give(tm)
        te = k.ch([max(0, d1 - ri(1, 3)), d1, d1, d1 + 1, ri(0, d1 + 2)])
        who = l2["party"] if l2["party"] != "ANY" else k.ch(PS)
        ev.append(k.act(who, ENDACT, te))
        fol = None
    elif shape == "n5":        # a notice when everything in the part has been done, or while something is open
        x = k.N("MUST", A, "a0", ri(2, 8), lest=k.N("MUST", B, "a1", ri(1, 4)) if k.pick(0.3) else None)
        part = x if k.pick(0.6) else k.R(x, k.N("MUST", B, "a1", ri(2, 8)))
        td = ri(0, 4)
        ev.append(k.act(A, "a0", td))
        if not isinstance(part, dict) or part["t"] == "comp":
            ev.append(k.act(B, "a1", td + ri(0, 3)))
        give(td + k.ch([-1, 0, 0, 1, 2, 3]) if td else ri(0, 3))
    elif shape == "n6":        # the part sees the notice: a permission to give it, and what it sets off (a plan)
        d1 = 4 + gap
        plan = k.N("MUST", C, "a2", ri(2, 5), lest=k.N("MUST", A, "a1", ri(1, 3)) if k.pick(0.3) else None)
        may = k.N("MAY", B, "notice", ri(3, 9), hence=plan, arg=d1)
        part = k.R(*k.sw(part, may))
        tm = 4 if k.pick(0.7) else ri(0, 6)
        give(tm, d1)
        if k.pick(0.3):
            nline["withdraw"] = wd
            ev.append(k.act(B, "withdraw", tm + k.ch([1, wd["within"], wd["within"] + 1]), d1))
    elif shape == "n7":        # EXPIRES AFTER n WHEN an act with no day: the count starts at the notice
        nline.update({"expr": "after", "n": ri(2, 6), "cond": None, "act": "warn"})
        ev.append(k.act(B, "warn", ri(0, 5)))
        if k.pick(0.4):
            ev.append(k.act(B, "warn", ri(3, 9)))
    else:                       # n8: what stands beside the part goes on; an ending inside ends first, and the last day still comes
        beside = k.ch([k.N("SHANT", C, "a2", None), k.N("MUST", C, "a2", ri(8, 16)), k.N("SHANT", C, "a2", ri(2, 14))])
        if k.pick(0.5):
            inner_fol = k.N("MUST", A, "a1", ri(2, 5), lest=k.N("MUST", B, "a2", ri(1, 3)) if k.pick(0.4) else None)
            inner = {"t": "until", "lines": [{"kind": "act", "party": k.ch([A, B, C, "ANY"]), "act": ENDACT, "guard": None, "hence": None}], "part": part, "hence": inner_fol}
            part = inner
            tm = ri(0, 4)
            d1 = give(tm)
            ev.append(k.act(inner["lines"][0]["party"] if inner["lines"][0]["party"] != "ANY" else k.ch(PS), ENDACT, ri(tm, d1 + 1)))
        else:
            tm = ri(0, 4)
            give(tm)
    node = {"t": "until", "lines": lines, "part": part, "hence": fol if len(lines) == 1 else None}
    contract = node if beside is None else k.R(*k.sw(node, beside))
    ss = m.sites(contract, defs=defs)
    last = max([d for _, d in notices] + [0])
    # other events on whole days; the last one past the last day
    extra = [d for _, d in notices] + [tm for tm, _ in notices]
    L0 = max(last, 3)
    more = k.evs(ss, L0, extra=extra, n=ri(2, 6), spice=0.2)
    ev = sorted(ev + more, key=lambda e: e["t"])
    ev = k.tail(ev, L0, p=0.95, extra=4)
    return case(seed, contract, ev, defs, nprobe, k, tag=shape)


# ------------------------------------------------------------------ family `breached-first`: the part was breached before the ending (UNTIL-SPEC §2, rule 2: what follows still runs)

def breached_first_case(seed, shape, nprobe):
    k = K(seed)
    ri = k.ri
    defs = {}
    ENDP = k.ch([A, B, C, "ANY"])
    end_who = lambda: ENDP if ENDP != "ANY" else k.ch(PS)
    w = ri(1, 4)
    ev = []
    beside = None
    if shape == "x1":          # a missed duty, another still pending
        x = k.N("MUST", B, "a0", w, lest=k.N("MUST", A, "a1", ri(2, 5)) if k.pick(0.5) else None)
        y = k.N("MUST", A, "a1", w + ri(1, 5), lest=k.N("MUST", C, "a2", ri(1, 3)) if k.pick(0.3) else None)
        part = k.R(*k.sw(x, y))
        te = w + k.ch([0, 1, 1, 2, 3, 4])
    elif shape == "x2":        # a broken ban, with a remedy or none, another duty pending
        tv = ri(1, 4)
        rem = k.N("MUST", A, "a1", ri(2, 5)) if k.pick(0.6) else None
        x = k.N("SHANT", B, "a0", ri(tv + 1, tv + 5) if k.pick(0.7) else None, lest=rem)
        y = k.N("MUST", C, "a2", tv + ri(2, 8))
        part = k.R(*k.sw(x, y))
        ev.append(k.act(B, "a0", tv))
        w = tv
        te = tv + k.ch([0, 1, 1, 2, 3, 5])
    elif shape == "x3":        # a missed duty with a remedy that is kept (done after, or before, the ending, or never)
        rem = k.N("MUST", A, "a1", ri(2, 6), hence=k.N("MUST", A, "a2", ri(2, 4)) if k.pick(0.4) else None)
        x = k.N("MUST", B, "a0", w, lest=rem)
        part = x if k.pick(0.5) else k.R(*k.sw(x, k.N("MUST", C, "a2", w + ri(2, 6))))
        te = w + k.ch([1, 1, 2, 3])
        ev.append(k.act(A, "a1", te + k.ch([-1, 0, 1, 2, 3])))
    elif shape == "x4":        # both a missed duty and a broken ban, and a follow with a remedy of its own
        tv = ri(1, 3)
        ban = k.N("SHANT", B, "a0", ri(tv + 1, tv + 4), lest=k.N("MUST", A, "a1", ri(2, 4)) if k.pick(0.5) else None)
        x = k.N("MUST", C, "a2", w)
        part = k.R(*k.sw(ban, x))
        ev.append(k.act(B, "a0", tv))
        te = max(tv, w) + k.ch([1, 1, 2, 4])
    elif shape == "x5":        # something armed after the breach: a duty done after the breach leads on; a duty missed earlier is the breach
        z = k.N("MUST", C, "a2", w)
        nxt = k.N("MUST", B, "a1", ri(3, 8), lest=k.N("MUST", A, "a2", ri(1, 3)) if k.pick(0.3) else None)
        first = k.N("MUST", B, "a0", w + ri(1, 4), hence=nxt)
        part = k.R(*k.sw(z, first))
        ev.append(k.act(B, "a0", w + ri(1, 3)))
        te = w + k.ch([2, 3, 4, 6])
    else:                       # x6: the breach is shown only by the ending event itself (the deadline is earlier than the act), a read in the line, a line of its own HENCE
        x = k.N("MUST", B, "a0", w, lest=k.N("MUST", A, "a1", ri(2, 5)) if k.pick(0.5) else None)
        y = k.N("MUST", C, "a2", w + ri(1, 6))
        part = k.R(*k.sw(x, y))
        te = w + k.ch([1, 1, 2])
        beside = k.N("MAY", C, "a1", ri(4, 10)) if k.pick(0.4) else None
    fol = k.after()
    line = {"kind": "act", "party": ENDP, "act": ENDACT, "guard": None, "hence": None}
    if shape == "x6" and k.pick(0.6):
        line["guard"] = k.guard(m.sites(part))
    node = {"t": "until", "lines": [line], "part": part, "hence": None}
    if fol is not None:
        if k.pick(0.3):
            line["hence"] = fol
        else:
            node["hence"] = fol
    contract = node if beside is None else k.R(*k.sw(node, beside))
    ev.append(k.act(end_who(), ENDACT, te))
    if k.pick(0.25):
        ev.append(k.act(end_who(), ENDACT, te + ri(0, 3)))
    ss = m.sites(contract)
    more = k.evs(ss, te, extra=[w, te], n=ri(2, 5), spice=0.2)
    ev = sorted(ev + more, key=lambda e: e["t"])
    ev = k.tail(ev, te, p=0.8)
    return case(seed, contract, ev, defs, nprobe, k, dval=0.5, p_half=0.5, tag=shape)


# ------------------------------------------------------------------ family `kinds`: several lines on one part, windows, an ending inside an ended part, a remedy with an ending, the ban shorthand

def kinds_case(seed, shape, nprobe, ob=False):
    k = K(seed)
    ri = k.ri
    defs = {}
    ev = []
    beside = None
    if shape == "s2":          # several ending lines (§2.1), mixing UNTIL and EXPIRES, each with its own HENCE
        kind = k.ch(["uu", "ue", "ee", "ue", "tie"])
        x = k.N("MUST", B, "a0", ri(2, 9), lest=k.N("MUST", A, "a1", ri(1, 4)) if k.pick(0.4) else None)
        y = k.N("MUST", C, "a2", ri(3, 12))
        part = k.R(*k.sw(x, y)) if k.pick(0.6) else x
        L1, L2 = ri(2, 8), ri(2, 8)
        if kind == "tie":
            L2 = L1
        ua = lambda who, act_, h=None: {"kind": "act", "party": who, "act": act_, "guard": None, "hence": h or k.after()}
        if kind == "uu":
            lines = [ua(k.ch([A, B, C, "ANY"]), ENDACT), ua(k.ch([A, B, C, "ANY"]), ENDACT if k.pick(0.4) else "a1")]
        elif kind == "ee":
            lines = [exp_line(k, L1, "on", k.after()), exp_line(k, L2, k.ch(["on", "after"]), k.after())]
        else:
            lines = [ua(k.ch([A, B, C, "ANY"]), ENDACT), exp_line(k, L1, hence=k.after())]
            if k.pick(0.5):
                lines.reverse()
        for ln_ in lines:
            if ln_.get("hence") is None:
                ln_["hence"] = k.N("MUST", k.ch(PS), "a2", ri(2, 4))
        node = {"t": "until", "lines": lines, "part": part, "hence": None}
        Lm = min([l.get("on", l.get("n", 99)) for l in lines if l.get("kind") != "act"] + [9])
        extra = [Lm] + ([L1, L2] if kind != "uu" else [])
        fixed = []
        for l in lines:
            if l.get("kind") == "act" and k.pick(0.7):
                fixed.append(k.act(l["party"] if l["party"] != "ANY" else k.ch(PS), l["act"], ri(0, Lm + 2) if k.pick(0.5) else Lm + k.ch([-1, 0, 1])))
        contract = node
        ss = m.sites(contract)
        ev = k.evs(ss, Lm, extra=extra, fixed=fixed)
        ev = k.tail(ev, Lm)
    elif shape == "win":       # a window on an ending line (§1.1 rule 6): AFTER, WITHIN, AFTER..WITHIN, counted from the start of the part
        x = k.N("MUST", B, "a0", ri(3, 10), lest=k.N("MUST", A, "a1", ri(1, 4)) if k.pick(0.4) else None)
        y = k.N("MUST", C, "a2", ri(4, 12))
        part = k.R(*k.sw(x, y)) if k.pick(0.7) else x
        wk = k.ch(["after", "within", "both"])
        ln = {"kind": "act", "party": k.ch([A, B, C, "ANY"]), "act": ENDACT, "guard": None, "hence": None, "after": None, "within": None}
        if wk in ("after", "both"):
            ln["after"] = ri(1, 4)
        if wk in ("within", "both"):
            ln["within"] = ri(1, 5)
        node = {"t": "until", "lines": [ln], "part": part, "hence": k.after()}
        lo = ln["after"] or 0
        hi = lo + (ln["within"] if ln["within"] is not None else 8) if ln["after"] is not None else (ln["within"] if ln["within"] is not None else 9)
        ev = []
        for _ in range(ri(2, 4)):
            ev.append(k.act(ln["party"] if ln["party"] != "ANY" else k.ch(PS), ENDACT, max(0, k.ch([lo - 1, lo, lo, lo + 1, hi - 1, hi, hi, hi + 1, hi + 2]))))
        ss = m.sites(node)
        ev += k.evs(ss, hi, extra=[lo, hi], n=ri(2, 5), spice=0.2)
        ev.sort(key=lambda e: e["t"])
        contract = node
        ev = k.tail(ev, hi + 1, p=0.5)
    elif shape == "nest":      # an ending inside a part that is ended (§6.5, §6.3 rule 8)
        mode = k.ch(["ue", "eu", "uu", "ee"])
        x = k.N("MUST", B, "a0", ri(2, 8))
        inner_fol = k.N("MUST", A, "a1", ri(2, 8), lest=k.N("MUST", C, "a2", ri(1, 3)) if k.pick(0.5) else None)
        Li, Lo = ri(2, 7), ri(2, 9)
        ua = lambda who: {"kind": "act", "party": who, "act": ENDACT, "guard": None, "hence": None}
        ua2 = lambda who: {"kind": "act", "party": who, "act": "a2", "guard": None, "hence": None}
        inner_line = (exp_line(k, Li, "on") if mode[1] == "e" else ua2(k.ch([A, B, C, "ANY"])))
        inner = {"t": "until", "lines": [inner_line], "part": x, "hence": inner_fol}
        outer_part = inner if k.pick(0.6) else k.R(*k.sw(inner, k.N("MUST", C, "a1", ri(3, 10))))
        outer_line = (exp_line(k, Lo, "on") if mode[0] == "e" else ua(k.ch([A, B, C, "ANY"])))
        outer_fol = k.after()
        node = {"t": "until", "lines": [outer_line], "part": outer_part, "hence": outer_fol}
        contract = node
        ss = m.sites(contract)
        Lm = max(Li, Lo)
        fixed = []
        for l in (inner_line, outer_line):
            if l["kind"] == "act" and k.pick(0.85):
                fixed.append(k.act(l["party"] if l["party"] != "ANY" else k.ch(PS), l["act"], ri(0, Lm + 1)))
        ev = k.evs(ss, Lm, extra=[Li, Lo], fixed=fixed, n=ri(2, 6))
        ev = k.tail(ev, Lm)
    elif shape == "rem":       # a remedy with an ending of its own (§2 rule 4)
        who_end = k.ch([A, B, "ANY"])
        rep = k.N("MUST", B, "a1", ri(2, 6), hence=k.N("MUST", B, "a2", ri(2, 4)) if k.pick(0.4) else None)
        iline = {"kind": "act", "party": who_end, "act": "a2" if k.pick(0.3) else "a0", "guard": None, "hence": None}
        irem_fol = k.N("MUST", C, "a2", ri(2, 5)) if k.pick(0.7) else None
        inner = {"t": "until", "lines": [iline], "part": rep, "hence": irem_fol}
        x = k.N("MUST", B, "a0", ri(1, 3), lest=inner)
        y = k.N("MUST", C, "a2", ri(4, 10)) if k.pick(0.4) else None
        part = x if y is None else k.R(*k.sw(x, y))
        oline = {"kind": "act", "party": k.ch([A, B, C, "ANY"] if ob else [A, C, "ANY"]), "act": ENDACT, "guard": None, "hence": None}
        node = {"t": "until", "lines": [oline], "part": part, "hence": k.after()}
        contract = node
        te = x["within"] + ri(1, 3)
        ev = [k.act(oline["party"] if oline["party"] != "ANY" else k.ch(PS), ENDACT, te)]
        ev.append(k.act(iline["party"] if iline["party"] != "ANY" else k.ch(PS), iline["act"], te + k.ch([-1, 0, 1, 2, 3, 4])))
        if k.pick(0.5):
            ev.append(k.act(B, "a1", te + k.ch([-1, 0, 1, 2])))
        ss = m.sites(contract)
        ev += k.evs(ss, te, extra=[te], n=ri(1, 4), spice=0.2)
        ev.sort(key=lambda e: e["t"])
        ev = k.tail(ev, te, p=0.6)
    else:                       # ban: the UNTIL shorthand on a ban, and the ban's own LEST after it
        lest = k.N("MUST", A, "a1", ri(2, 5), hence=k.N("MUST", B, "a2", ri(1, 3)) if k.pick(0.3) else None) if k.pick(0.6) else None
        ban = k.N("SHANT", C, "a0", ri(3, 10) if k.pick(0.5) else None, lest=lest)
        ln = {"kind": "act", "party": k.ch([A, B, "ANY"]), "act": ENDACT, "guard": None, "hence": None}
        node = {"t": "until", "lines": [ln], "part": ban, "hence": None, "short": True}
        beside = k.N("MUST", B, "a1", ri(2, 8)) if k.pick(0.4) else None
        contract = node if beside is None else k.R(*k.sw(node, beside))
        ss = m.sites(contract)
        ev = [k.act(C, "a0", ri(0, 8)) for _ in range(ri(0, 2))]
        if k.pick(0.85):
            ev.append(k.act(ln["party"] if ln["party"] != "ANY" else k.ch(PS), ENDACT, ri(0, 8)))
        ev += k.evs(ss, 8, extra=[ban["within"] or 5], n=ri(1, 4), spice=0.15)
        ev.sort(key=lambda e: e["t"])
        ev = k.tail(ev, 8, p=0.5)
    return case(seed, contract, ev, defs, nprobe, k, dval=1, p_half=0.5, tag=shape)


# ------------------------------------------------------------------ families `corners` and `narrow`: shapes for rules that the families above seldom reach

def corners_case(seed, shape, nprobe):
    k = K(seed)
    ri = k.ri
    defs = {}
    if shape == "rem2":        # shape rem again, with the party in breach among the people who may write the outer ending line (§2 rule 4)
        c = kinds_case(seed, "rem", nprobe, ob=True)
        c["shape"] = "rem2"
        return c
    if shape == "nest2":       # shape nest again, for more contracts with an ending inside a part that is ended (§6.5)
        c = kinds_case(seed, "nest", nprobe)
        c["shape"] = "nest2"
        return c
    if shape == "late":        # a ban kept to the last day: what follows it is a duty with no date that arises only because the day is over (§6.1)
        L = ri(3, 9)
        wb = k.ch([L - 2, L - 1, L, L, L])
        ban = k.N("SHANT", B, "a0", max(1, wb), hence=k.N("MUST", k.ch([A, C]), "a2", None))
        other = k.N("MUST", A, "a1", L + k.ch([-2, 0, 1]), lest=k.N("MUST", C, "a2", ri(1, 3)) if k.pick(0.4) else None) if k.pick(0.5) else None
        part = ban if other is None else k.R(*k.sw(ban, other))
        node = {"t": "until", "lines": [exp_line(k, L)], "part": part, "hence": k.after()}
        ss = m.sites(node)
        ev = k.tail(k.evs(ss, L, extra=[wb, L], n=ri(2, 6), spice=0.15), L, p=0.95)
        return case(seed, node, ev, defs, nprobe, k, tag=shape)
    if shape == "tie2":        # two ending lines that one event matches, each with its own HENCE (§2.1: the line written first counts); or an act on the day of a last day
        kind = k.ch(["aa", "aa", "ea", "ae"])
        L = ri(3, 8)
        x = k.N("MUST", B, "a0", ri(L + 1, L + 4), lest=k.N("MUST", A, "a1", ri(1, 4)) if k.pick(0.3) else None)
        part = x if k.pick(0.5) else k.R(*k.sw(x, k.N("MUST", C, "a1", ri(L + 1, L + 5))))
        h1 = k.N("MUST", C, "a2", ri(2, 4), lest=k.N("MUST", A, "a0", ri(1, 3)) if k.pick(0.3) else None)
        h2 = k.N("MUST", A, "a1", ri(2, 4), lest=k.N("MUST", C, "a0", ri(1, 3)) if k.pick(0.3) else None)
        who = k.ch([A, C])
        ua = lambda p, h: {"kind": "act", "party": p, "act": ENDACT, "guard": None, "hence": h}
        if kind == "aa":
            lines = [ua(k.ch([who, "ANY"]), h1), ua(k.ch([who, "ANY"]), h2)]
            te = ri(1, L + 2)
        else:
            e = exp_line(k, L, "on", h2)
            a = ua(k.ch([who, "ANY"]), h1)
            lines = [e, a] if kind == "ea" else [a, e]
            te = L if k.pick(0.7) else L + k.ch([-1, 1])
        node = {"t": "until", "lines": lines, "part": part, "hence": None}
        ss = m.sites(node)
        ev = [k.act(who, ENDACT, te)]
        more = k.evs(ss, L, extra=[te], n=ri(1, 4), spice=0.15)
        ev = sorted(ev + more, key=lambda e: e["t"])
        ev = k.tail(ev, max(L, te), p=0.95)
        return case(seed, node, ev, defs, nprobe, k, tag=shape)
    if shape == "nest3":       # §6.5, narrow: an inner part with a last day and a follow-up, an outer ending (act, or an earlier last day) that comes first; few sites, so that reads reach the follow-up
        Li = ri(5, 9)
        x = k.N("MUST", B, "a0", Li + ri(1, 4))
        ifol = k.N("MUST", A, "a1", ri(2, 5), lest=k.N("MUST", C, "a2", ri(1, 3)) if k.pick(0.3) else None)
        inner = {"t": "until", "lines": [exp_line(k, Li, "on")], "part": x, "hence": ifol}
        outer_part = inner if k.pick(0.6) else k.R(*k.sw(inner, k.N("MUST", C, "a1", ri(Li + 1, Li + 5))))
        if k.pick(0.5):
            Lo = ri(2, Li - 1)
            oline = exp_line(k, Lo, "on")
            te = Lo
        else:
            te = ri(1, Li - 1)
            who = k.ch([A, B, C, "ANY"])
            oline = {"kind": "act", "party": who, "act": ENDACT, "guard": None, "hence": None}
        node = {"t": "until", "lines": [oline], "part": outer_part, "hence": k.after() if k.pick(0.5) else None}
        ss = m.sites(node)
        ev = []
        if oline["kind"] == "act":
            ev.append(k.act(oline["party"] if oline["party"] != "ANY" else k.ch(PS), ENDACT, te))
        ev += k.evs(ss, Li, extra=[Li, te], n=ri(1, 3), spice=0.1)
        ev = sorted(ev, key=lambda e: e["t"])
        ev = k.tail(ev, Li, p=1.0, extra=3)
        return case(seed, node, ev, defs, nprobe, k, tag=shape)
    if shape == "tie3":        # §6.3 rule 5 against §2.1, narrow: two notice lines, a notice for the same day on each, the line written second given first; few sites
        d = ri(5, 9)
        x = k.N("MUST", B, "a0", d + ri(3, 6))
        h1 = k.N("MUST", C, "a2", ri(2, 4), lest=k.N("MUST", A, "a0", ri(1, 2)) if k.pick(0.3) else None)
        h2 = k.N("MUST", C, "a1", ri(2, 4))
        mk = lambda who, h: {"kind": "notice", "party": who, "act": "notice", "cond": None, "expr": "on", "withdraw": None, "hence": h}
        l1, l2 = mk(B, h1), mk(A, h2)
        node = {"t": "until", "lines": [l1, l2], "part": x, "hence": None}
        t1, t2 = ri(0, 2), ri(0, 2)
        first = k.ch([1, 2])
        if first == 1:
            t2 = t1 + ri(1, 2)
        else:
            t1 = t2 + ri(1, 2)
        ev = [k.act(B, "notice", t1, d), k.act(A, "notice", t2, d if k.pick(0.85) else d + 1)]
        ss = m.sites(node)
        ev += k.evs(ss, d, extra=[d], n=ri(0, 2), spice=0.1)
        ev = sorted(ev, key=lambda e: e["t"])
        ev = k.tail(ev, d + 1, p=1.0, extra=3)
        return case(seed, node, ev, defs, nprobe, k, tag=shape)
    if shape == "done2":       # §6.3 rule 11 against §1.7 and rule 5, narrow: a notice while the part is open, the part done, then a second notice (an earlier day) given when all is done
        D1 = ri(7, 10)
        x = k.N("MUST", A, "a0", D1 + ri(2, 5))
        h1 = k.N("MUST", C, "a2", ri(2, 3))
        two = k.pick(0.5)
        mk = lambda who, h: {"kind": "notice", "party": who, "act": "notice", "cond": None, "expr": "on", "withdraw": None, "hence": h}
        lines = [mk(B, h1)]
        if two:
            lines.append(mk(C, k.N("MUST", B, "a1", ri(2, 3))))
            if k.pick(0.5):
                lines.reverse()
        node = {"t": "until", "lines": lines, "part": x, "hence": h1 if not two else None}
        if not two:
            lines[0]["hence"] = None
        t1 = ri(0, 2)
        t2 = t1 + ri(0, 2)
        t3 = t2 + ri(1, 2)
        D2 = max(t3, D1 - ri(1, 4))
        who1 = B
        who2 = B if not two else C
        ev = [k.act(who1, "notice", t1, D1), k.act(A, "a0", t2), k.act(who2, "notice", t3, D2 if k.pick(0.8) else D1 + ri(0, 2))]
        ss = m.sites(node)
        ev += k.evs(ss, D1, extra=[D1, D2], n=ri(0, 2), spice=0.1)
        ev = sorted(ev, key=lambda e: e["t"])
        ev = k.tail(ev, D1, p=1.0, extra=3)
        return case(seed, node, ev, defs, nprobe, k, tag=shape)
    if shape == "done":        # §6.3 rule 11, narrow: a notice given when everything in the part is done ends nothing; what follows the heading never runs
        gap = ri(2, 4)
        x = k.N("MUST", A, "a0", ri(3, 8))
        fol = k.N("MUST", C, "a2", ri(2, 4)) if k.pick(0.8) else k.N("MUST", C, "a2", ri(2, 4), lest=k.N("MUST", A, "a1", ri(1, 3)))
        nline = {"kind": "notice", "party": B, "act": "notice", "cond": k.ch([{"gap": gap}, None]), "expr": "on", "withdraw": None, "hence": None}
        node = {"t": "until", "lines": [nline], "part": x, "hence": fol}
        td = ri(0, 3)
        tn = td + k.ch([0, 1, 1, 2, 3])
        day = tn + gap + ri(0, 3)
        ev = [k.act(A, "a0", td), k.act(B, "notice", tn, day)]
        ss = m.sites(node)
        ev += k.evs(ss, day, extra=[day], n=ri(0, 2), spice=0.1)
        ev = sorted(ev, key=lambda e: e["t"])
        ev = k.tail(ev, day, p=1.0, extra=3)
        return case(seed, node, ev, defs, nprobe, k, tag=shape)
    # the notice shapes: tie (two notice lines, each with its own HENCE) and past (notices naming a past day, withdrawals with no line)
    gap = ri(2, 5)
    def nl(party, hence):
        return {"kind": "notice", "party": party, "act": "notice", "cond": k.ch([{"gap": gap}, {"abs": ri(0, 3)}, None]), "expr": "on", "withdraw": None, "hence": hence}
    x = k.N("MUST", A, "a0", ri(4, 12), lest=k.N("MUST", B, "a1", ri(1, 4)) if k.pick(0.4) else None)
    part = k.R(*k.sw(x, k.N("MUST", C, "a2", ri(5, 14)))) if k.pick(0.6) else x
    ev = []
    if shape == "tie":
        l1, l2 = nl(B, k.N("MUST", C, "a2", ri(2, 4))), nl(A, k.N("MUST", C, "a1", ri(2, 4)))
        lines = [l1, l2]
        d = ri(5, 10)
        tb, ta = ri(0, 3), ri(0, 3)
        ev.append(k.act(B, "notice", tb, d if k.pick(0.8) else d + 1))
        ev.append(k.act(A, "notice", ta, d))
        if k.pick(0.4):
            ev.append(k.act(k.ch([A, B]), "notice", ri(0, 4), d + ri(0, 3)))
        L0 = d
    else:                      # past
        nline = nl(B, k.N("MUST", C, "a2", ri(2, 4)) if k.pick(0.7) else None)
        lines = [nline]
        if k.pick(0.3):
            nline["withdraw"] = {"party": B, "act": "withdraw", "within": ri(4, 9)}      # a time long enough that the last day can be past
        tm = ri(2, 6)
        ev.append(k.act(B, "notice", tm, max(0, tm - ri(1, 3))))                         # a day already past
        dd = tm + gap + ri(0, 3)
        if k.pick(0.7):
            ev.append(k.act(B, "notice", tm + ri(0, 2), dd))                              # and a good one
        for _ in range(ri(1, 3)):                                                          # withdrawals, with a line or without
            ev.append(k.act(B, "withdraw", ri(tm, dd + 4), dd if k.pick(0.7) else max(0, tm - 1)))
        L0 = dd
    node = {"t": "until", "lines": lines, "part": part, "hence": None}
    ss = m.sites(node)
    more = k.evs(ss, L0, extra=[L0], n=ri(2, 5), spice=0.2)
    ev = sorted(ev + more, key=lambda e: e["t"])
    ev = k.tail(ev, L0, p=0.95, extra=4)
    return case(seed, node, ev, defs, nprobe, k, tag=shape)


# ------------------------------------------------------------------ families `until`, `until-remedy`, `until-choice`: one UNTIL on one part

def until_contract(rng, shape):
    """Family `until`: contracts with an UNTIL, one ending line on one part.
    The part holds what the spec names: a duty with a remedy, a RAND of duties, an ROR that may settle before the ending, an EVERY group, a chain of HENCEs,
    a claim and a repair as remedies, a ban.  The ending act comes before or after a deadline, at the same stamp as another event, and an ending line
    may carry a PROVIDED read.  Returns (contract, events, defs).
    u1 a duty with a remedy;  u2 a RAND of duties, one with a remedy;  u3 an ROR (it may settle before the ending);  u4 an EVERY group;
    u5 a HENCE chain;  u6 a claim or a repair as the remedy;  u7 a ban, the ending act perhaps the one it forbids;  u8 the part beside a clause that reads it;
    u9 events packed on the stamp of the ending;  u10 a read in the ending line"""
    A, B, Cc = "Alice", "Bob", "Carol"
    R_ = lambda l, r: {"t": "comp", "op": "RAND", "l": l, "r": r}
    O_ = lambda l, r: {"t": "comp", "op": "ROR", "l": l, "r": r}
    BREACH = {"t": "term", "kind": "BREACH"}
    pick = lambda p: rng.random() < p
    ri = rng.randint
    ENDACT = "a3"

    def N(modal, party, a, w, hence=None, lest=None):
        return norm(rng, modal, party, a, w, hence=hence, lest=lest)

    def rep(party, a, w=None):
        return N("MUST", party, a, w or ri(2, 4))

    def sw(l, r, p=0.5):
        return (r, l) if pick(p) else (l, r)

    def guard(targets, asofmax=3):
        t = rng.choice(targets)
        modal = "MUST" if t["modal"] in ("MUST", "DO") else t["modal"]
        words = [w for w in m.READ_WORDS if modal in m.WORD_MODAL[w]]
        r = rng.random()
        bearer = "_" if r < 0.45 else (t["party"] if r < 0.9 else rng.choice(m.PARTIES))
        return {"word": rng.choice(words), "asof": rng.choice([None, None, None, 0, ri(0, asofmax)]), "neg": pick(0.15),
                "pat": {"bearer": bearer, "modal": modal, "action": t["act"], "under": rng.choice([None, None, None, "LEST", "HENCE"])}}

    def after():
        return rng.choice([None, N("MUST", rng.choice([A, B, Cc]), "a2", ri(2, 5)), N("MUST", rng.choice([A, B, Cc]), "a2", ri(2, 5), lest=rep(rng.choice([A, B, Cc]), "a1"))])

    def until(part, targets, party=None, p_guard=0.3, act=ENDACT):
        who = party or rng.choice([A, B, Cc, "ANY"])
        line = {"party": who, "act": act, "guard": guard(targets) if pick(p_guard) else None, "hence": None}
        fol = after()
        node = {"t": "until", "lines": [line], "part": part, "hence": None}
        if fol is not None:
            if pick(0.3): line["hence"] = fol
            else: node["hence"] = fol
        return node, line

    def evs(ss, line, force_end=0.85, tmax=None):
        events = []; t = 0
        n = ri(3, 8)
        i_end = ri(0, n - 1) if pick(force_end) else -1
        n_end = rng.choice([1, 1, 1, 2])
        for i in range(n):
            if pick(0.12):
                t += rng.choice([1, 2, 3, 5]); events.append({"k": "wait", "t": t}); continue
            t += rng.choice([0, 0, 1, 1, 1, 2, 2, 3, 4])
            if (i == i_end or (n_end > 1 and pick(0.15))):
                p = line["party"] if line["party"] != "ANY" else rng.choice(m.PARTIES)
                if pick(0.12): p = rng.choice(m.PARTIES)
                events.append({"k": "act", "p": p, "a": line["act"], "arg": None, "t": t}); continue
            s = rng.choice(ss)
            party, act = s["party"], s["act"]
            r = rng.random()
            if r < 0.12: party = rng.choice(m.PARTIES)
            elif r < 0.2: act = rng.choice(["a0", "a1", "a2", "a3"])
            events.append({"k": "act", "p": party, "a": act, "arg": None, "t": t})
        return events

    part = None; beside = None
    if shape == "u1":
        rem = N("MUST", B, "a1", ri(2, 4), hence=rep(B, "a2") if pick(0.3) else None)
        part = N("MUST", B, "a0", ri(1, 4), lest=rem); targets = [part, rem]
    elif shape == "u2":
        rem = N("MUST", A, "a1", ri(2, 4))
        x = N("MUST", A, "a0", ri(1, 4), lest=rem); y = N("MUST", B, "a2", ri(2, 6), lest=rep(B, "a1") if pick(0.3) else None)
        part = R_(*sw(x, y)); targets = [x, y, rem]
    elif shape == "u3":
        x = N("MUST", A, "a0", ri(1, 5), lest=rep(A, "a1") if pick(0.3) else None); y = N("MUST", B, "a1", ri(2, 6), lest=rep(B, "a2") if pick(0.3) else None)
        part = O_(*sw(x, y)); targets = [x, y]
        if pick(0.4):
            z = N("MUST", Cc, "a2", ri(2, 7)); part = R_(*sw(part, z)); targets.append(z)
    elif shape == "u4":
        w = ri(1, 4)
        hence = rep(A, "a2") if pick(0.5) else None
        lest = rep(B, "a2") if pick(0.5) else BREACH
        e = {"t": "every", "kind": rng.choice(["barrier", "fork"]), "modal": "MUST", "act": "a1", "arg": None, "within": w, "members": [B, Cc],
             "hence": hence or {"t": "term", "kind": "FULFILLED"}, "lest": lest, "id": 0}
        if e["kind"] == "barrier" and w >= 2 and pick(0.4): e["jwithin"] = ri(1, w - 1)
        part = e; targets = [m.member_norm(e, B)] + ([hence] if hence else []) + ([lest] if lest is not BREACH else [])
    elif shape == "u5":
        nxt = N("MUST", B, "a1", ri(2, 5), lest=rep(B, "a2") if pick(0.5) else None)
        part = N("MUST", A, "a0", ri(1, 4), hence=nxt); targets = [part, nxt]
    elif shape == "u6":
        if pick(0.5):
            pay = N("MUST", B, "a2", ri(2, 4))
            claim = N("MAY", A, "a1", ri(2, 5), hence=pay)
            part = N("MUST", B, "a0", ri(1, 3), lest=claim); targets = [part, claim, pay]
        else:
            test = N("MUST", B, "a2", ri(2, 4))
            repair = N("MUST", B, "a1", ri(2, 4), hence=test)
            part = N("MUST", B, "a0", ri(1, 3), lest=repair); targets = [part, repair, test]
    elif shape == "u7":
        ban = N("SHANT", A, "a0", ri(2, 6), lest=rep(A, "a1") if pick(0.6) else None)
        y = N("MUST", B, "a2", ri(2, 6))
        part = R_(*sw(ban, y)); targets = [ban, y]
    elif shape == "u8":
        x = N("MUST", B, "a0", ri(1, 4), lest=rep(B, "a1") if pick(0.5) else None)
        part = x; targets = [x]
        other = N("MAY", Cc, "a2", ri(3, 8)); other["guard"] = guard(targets)
        if pick(0.5): other["hence"] = rep(Cc, "a1")
        beside = other
    elif shape == "u9":
        s0 = ri(1, 4)
        x = N("MUST", B, "a0", s0, lest=N("MUST", B, "a1", ri(1, 3)))
        y = N("MUST", A, "a2", s0 + ri(0, 2))
        part = R_(*sw(x, y)); targets = [x, y]
    else:   # u10
        x = N("MUST", B, "a0", ri(1, 4), lest=rep(B, "a1") if pick(0.6) else None)
        part = x if pick(0.6) else R_(x, N("MUST", A, "a2", ri(2, 6))); targets = [x]
    node, line = until(part, targets, p_guard=(1.0 if shape == "u10" else 0.3))
    if shape == "u7" and pick(0.35):                       # the ending act is the one the ban forbids
        line["act"] = "a0"; line["party"] = A
    contract = node if beside is None else R_(*sw(node, beside))
    ss = m.sites(contract)
    events = evs(ss, line)
    if shape == "u9":                                       # pack events on one stamp: before, at, and after the ending act
        s1 = ri(1, 5)
        p = line["party"] if line["party"] != "ANY" else rng.choice(m.PARTIES)
        pk = [{"k": "act", "p": rng.choice(m.PARTIES), "a": rng.choice(["a0", "a1", "a2"]), "arg": None, "t": s1},
              {"k": "act", "p": p, "a": line["act"], "arg": None, "t": s1},
              {"k": "act", "p": rng.choice(m.PARTIES), "a": rng.choice(["a0", "a1", "a2"]), "arg": None, "t": s1}]
        events = [e for e in events if e["t"] < s1] + pk + [e for e in events if e["t"] > s1][:3]
    events.sort(key=lambda e: e["t"])
    return contract, events, {}



def until_remedy_contract(rng, shape):
    """Family `until-remedy`: aimed at three rules that the family `until` seldom reaches (the part does not see the ending act; a repair leads to
    nothing; a claim leads to what it claims).
    v1 a kept remedy that names the ending act;  v2 a repair done after (or before) the ending, with a next step;  v3 a claim before or after the ending;
    v4 a duty due on the day of the ending, or the day before it;  v5 a repair done before the ending with its next step pending;  v6 a kept ban"""
    A, B, Cc = "Alice", "Bob", "Carol"
    R_ = lambda l, r: {"t": "comp", "op": "RAND", "l": l, "r": r}
    pick = lambda p: rng.random() < p
    ri = rng.randint

    def N(modal, party, a, w, hence=None, lest=None):
        return norm(rng, modal, party, a, w, hence=hence, lest=lest)

    def sw(l, r, p=0.5):
        return (r, l) if pick(p) else (l, r)

    def act(p, a, t):
        return {"k": "act", "p": p, "a": a, "arg": None, "t": max(0, t)}

    def j(t, p=0.3):
        return t + (rng.choice([-1, 1]) if pick(p) else 0)

    ENDACT = "a3"
    end_party = rng.choice([A, B, Cc, "ANY"])
    who = lambda: end_party if end_party != "ANY" else rng.choice([A, B, Cc])
    w = ri(1, 3)
    events = []
    if shape == "v1":
        w2 = ri(2, 4)
        rem = N("MUST", B, ENDACT, w2)
        part = N("MUST", B, "a0", w, lest=rem)
        t1 = w + ri(1, w2)
        events = [act(who() if end_party != B else B, ENDACT, j(t1)), act(B, ENDACT, j(t1 + ri(0, 2))), act(B, "a0", j(w + 1, 0.2))]
        targets = [part, rem]
        line_party = end_party
    elif shape in ("v2", "v5"):
        w2, w3 = ri(2, 4), ri(2, 4)
        test = N("MUST", B, "a2", w3, lest=None)
        repair = N("MUST", B, "a1", w2, hence=test)
        part = N("MUST", B, "a0", w, lest=repair)
        t1 = w + ri(1, w2)
        if shape == "v2":      # the repair is done after the ending
            events = [act(who(), ENDACT, j(t1)), act(B, "a1", j(t1 + ri(0, 2))), act(B, "a2", j(t1 + ri(1, 4)))]
        else:                  # the repair is done before the ending: its next step is pending when the part ends
            tr = w + ri(1, 2)
            events = [act(B, "a1", j(tr)), act(who(), ENDACT, j(tr + ri(0, 3))), act(B, "a2", j(tr + ri(1, 4)))]
        targets = [part, repair, test]
        line_party = end_party
    elif shape == "v3":
        w2, w3 = ri(2, 4), ri(2, 4)
        pay = N("MUST", B, "a2", w3)
        claim = N("MAY", A, "a1", w2, hence=pay)
        part = N("MUST", B, "a0", w, lest=claim)
        t1 = w + ri(1, w2)
        ends = act(who(), ENDACT, j(t1)); cl = act(A, "a1", j(t1 + rng.choice([-1, 0, 1, 2])))
        events = sorted([ends, cl], key=lambda e: e["t"]) if pick(0.5) else [ends, cl]
        events += [act(B, "a2", j(t1 + ri(2, 5)))]
        targets = [part, claim, pay]
        line_party = end_party
    elif shape == "v4":
        x = N("MUST", B, "a0", ri(1, 4)); y = N("MUST", A, "a1", ri(1, 4))
        part = R_(*sw(x, y))
        t1 = x["within"] + rng.choice([0, 0, 1, -1])
        events = [act(who(), ENDACT, max(0, t1))]
        if pick(0.5): events.append(act(B, "a0", j(t1 + 2)))
        targets = [x, y]
        line_party = end_party
    else:   # v6
        w2 = ri(2, 5)
        ban = N("SHANT", B, "a1", w2, lest=None)
        part = N("MUST", B, "a0", w, lest=ban)
        t1 = w + ri(1, w2)
        events = [act(who(), ENDACT, j(t1)), act(B, "a1", j(t1 + ri(0, 3)))]
        if pick(0.4): events.insert(0, act(B, "a1", w + 1))
        targets = [part, ban]
        line_party = end_party
    guard = None
    if pick(0.25):
        t = rng.choice(targets)
        modal = "MUST" if t["modal"] in ("MUST", "DO") else t["modal"]
        words = [wd for wd in m.READ_WORDS if modal in m.WORD_MODAL[wd]]
        guard = {"word": rng.choice(words), "asof": rng.choice([None, None, 0, ri(0, 3)]), "neg": False,
                 "pat": {"bearer": "_", "modal": modal, "action": t["act"], "under": None}}
    line = {"party": line_party, "act": ENDACT, "guard": guard, "hence": None}
    fol = rng.choice([None, N("MUST", rng.choice([A, B, Cc]), "a2", ri(2, 5)), N("MUST", rng.choice([A, B, Cc]), "a2", ri(2, 5), lest=N("MUST", A, "a1", ri(2, 3)))])
    node = {"t": "until", "lines": [line], "part": part, "hence": fol}
    # the unrelated events and a closing wait
    for _ in range(ri(0, 2)):
        events.append(act(rng.choice([A, B, Cc]), rng.choice(["a0", "a1", "a2"]), ri(0, 8)))
    if pick(0.5):
        events.append({"k": "wait", "t": max(e["t"] for e in events) + ri(2, 6)})
    events.sort(key=lambda e: e["t"])
    return node, events, {}



def until_choice_contract(rng, shape):
    """Family `until-choice`: an ROR inside the part that settles before the ending.
    w1 R(O(x, y), z): x performed settles the ROR, then the ending, z still open;  w2 R(O(x, y), O(u, v)): one ROR settled, the other open at the ending;
    the ending comes at the stamp of the settling act, or one or two later; the dead side's party may still act."""
    A, B, Cc = "Alice", "Bob", "Carol"
    R_ = lambda l, r: {"t": "comp", "op": "RAND", "l": l, "r": r}
    O_ = lambda l, r: {"t": "comp", "op": "ROR", "l": l, "r": r}
    pick = lambda p: rng.random() < p
    ri = rng.randint

    def N(modal, party, a, w, hence=None, lest=None):
        return norm(rng, modal, party, a, w, hence=hence, lest=lest)

    def sw(l, r, p=0.5):
        return (r, l) if pick(p) else (l, r)

    def act(p, a, t):
        return {"k": "act", "p": p, "a": a, "arg": None, "t": max(0, t)}

    ENDACT = "a3"
    end_party = rng.choice([A, B, Cc, "ANY"])
    who = lambda: end_party if end_party != "ANY" else rng.choice([A, B, Cc])
    x = N("MUST", A, "a0", ri(2, 5)); y = N("MUST", B, "a1", ri(2, 6))
    z = N("MUST", Cc, "a2", ri(3, 8), lest=N("MUST", Cc, "a1", ri(2, 3)) if pick(0.4) else None)
    t1 = ri(0, 2)
    events = [act(A, "a0", t1)]
    if shape == "w1":
        part = R_(*sw(O_(*sw(x, y)), z)); targets = [x, y, z]
    else:
        u_ = N("MUST", Cc, "a2", ri(3, 7)); v_ = N("MUST", A, "a1", ri(3, 7))
        part = R_(*sw(O_(*sw(x, y)), O_(*sw(u_, v_)))); targets = [x, y, u_, v_]
    t2 = t1 + rng.choice([0, 0, 1, 2, 3])
    events.append(act(who(), ENDACT, t2))
    if pick(0.5): events.append(act(B, "a1", t2 + rng.choice([0, 1])))           # the dead side acts
    if pick(0.5): events.append(act(Cc, "a2", t2 + rng.choice([0, 1, 2])))
    if pick(0.3): events.insert(1, act(rng.choice([A, B, Cc]), rng.choice(["a0", "a1", "a2"]), t1))     # another event at the stamp of the settling act
    guard = None
    if pick(0.3):
        t = rng.choice(targets)
        modal = "MUST"
        words = [wd for wd in m.READ_WORDS if modal in m.WORD_MODAL[wd]]
        guard = {"word": rng.choice(words), "asof": rng.choice([None, None, 0, ri(0, 3)]), "neg": False,
                 "pat": {"bearer": "_", "modal": modal, "action": t["act"], "under": None}}
    line = {"party": end_party, "act": ENDACT, "guard": guard, "hence": None}
    fol = rng.choice([None, N("MUST", rng.choice([A, B, Cc]), "a2", ri(2, 5))])
    node = {"t": "until", "lines": [line], "part": part, "hence": fol}
    for _ in range(ri(0, 2)):
        events.append(act(rng.choice([A, B, Cc]), rng.choice(["a0", "a1", "a2"]), ri(0, 8)))
    if pick(0.5):
        events.append({"k": "wait", "t": max(e["t"] for e in events) + ri(2, 6)})
    events.sort(key=lambda e: e["t"])
    return node, events, {}


def until_case(contract_of):
    def make(seed, shape, nprobe):
        rng = random.Random(seed)
        unused_draws(rng)
        contract, events, defs = contract_of(rng, shape)
        probes = gen_probes(rng, contract, events, nprobe, defs=defs, p_half=0.5)
        return {"id": "c%05d" % seed, "seed": seed, "contract": contract, "events": events, "probes": probes, "shape": shape}
    return make


# ------------------------------------------------------------------ the table of families

def dated_case(seed, shape, nprobe):
    """Family `dated`: the shapes of `last-day` on a trace that starts on a date (1 June 2026 is day 0).  No notices: a notice's day is a NUMBER here."""
    c = last_day_case(seed, shape, nprobe)
    c["dates"] = "2026-06-01"
    return c


def records_case(seed, shape, nprobe):
    """Family `records`: the shapes of `last-day` with the parties records (a name), written as constants of that record (legalese/l4-ide#1594).  The answers are the same as for names."""
    c = last_day_case(seed, shape, nprobe)
    c["records"] = True
    return c


MAKERS = {
    "last-day": last_day_case,
    "records": records_case,
    "notice": notice_case,
    "breached-first": breached_first_case,
    "kinds": kinds_case,
    "dated": dated_case,
    "corners": corners_case,
    "narrow": corners_case,
    "until": until_case(until_contract),
    "until-remedy": until_case(until_remedy_contract),
    "until-choice": until_case(until_choice_contract),
}


def gen_case(family, seed, settings):
    """The case of a seed: settings is the family's entry in families.json ("base", "shapes", "reads")."""
    shapes = settings["shapes"]
    case = MAKERS[family](seed, shapes[(seed - settings["base"]) % len(shapes)], settings["reads"])
    case["id"] = "%s:%d" % (family, seed)
    return case
