"""The oracle: a simulator of regulative contracts and of the norm log, with the nine
words that read it.

Written from the specification and the documentation only (specs/todo/NORM-LOG-SPEC.md,
specs/todo/UNTIL-SPEC.md, doc/reference/regulative/*.md), never from the implementation.
A change to this file cites the section or the ruling that it follows; see README.md.
Where the documents do not decide a point, the read is marked with a flag (FLAGS below)
instead of the answer being trusted.

The reading of the documents that the code follows:

* events are taken in order; an event at time t first lets every deadline that is
  strictly earlier than t lapse, earliest deadline first, all norms with the same
  deadline together, and after each deadline the compounds are looked at (NORM-LOG-SPEC
  N20; consequences.md, "RAND and ROR"); then the event is offered as an act to every
  live norm whose window is open (deadline inclusive: "an event exactly at the deadline
  is in time").
* a continuation armed by an act (the HENCE of a performed MUST, DO or MAY, the LEST of a
  violated SHANT) is not offered that same event ("a HENCE continuation is handed only the
  tail of the stream", NORM-LOG-SPEC section 1); a continuation armed by a lapse is offered
  the event that revealed it (consequences.md, "When the next clock starts").
* two instants per entry (N3): effective is the instant the fate took effect, observed the
  stamp of the event that showed it; a norm armed by a hand-off is armed effective at the
  hand-off's clock (the missed deadline, the act's time, the window's end) and observed at
  the revealing event; a norm of the root is armed at 0, observed 0.
* RAND: breached as soon as either side is; fulfilled when both are.  ROR: fulfilled as
  soon as either is (the other side is dropped when that happens), breached when both are.
* what an ending line does to a part: UNTIL-SPEC section 2 and, for a last day and a
  notice, section 6.
* the words that read the log: norm-log-read.md and NORM-LOG-SPEC N8, N13 and N18.

A test `"name" in MUT` marks a place where one rule can be made wrong on purpose; the names
are listed in mutants.py, and MUT is empty in ordinary use.
"""
import copy

import model

MUT = set()


def make_wrong(*names):
    """Make these rules wrong (none: the oracle as it is meant)."""
    MUT.clear()
    MUT.update(names)


# Every flag the oracle can put on a read: what the documents leave open, or record as a known gap.
# A flag never changes an answer.  README.md says what a flag is and who may remove one.
FLAGS = {
    # -- the documents do not decide the point ("open")
    "same-stamp-second-event":
        ("open", "NORM-LOG-SPEC N19, N20", "a read at a later event of one instant turns on what an earlier event of that instant wrote; read here as N20 says of a guard (it sees it)"),
    "guard-asof-in-future":
        ("open", "norm-log-read.md", "a PROVIDED inside the contract asks about an instant after its own event; the run stops there, which is not modelled"),
    "ror-join-observed-ambiguous":
        ("open", "NORM-LOG-SPEC N3; consequences.md", "when a breached ROR was shown: N3 takes the later of its sides' observed instants, the page anchors the breach at the first failure shown"),
    "lest-fulfilled-literal":
        ("open", "NORM-LOG-SPEC N8", "whether a failure whose LEST is the word FULFILLED is repaired"),
    "lapsed-may-with-continuation":
        ("open", "NORM-LOG-SPEC N8", "whether a remedy that is a MAY repairs when it lapses and its LEST arms something"),
    "violated-shant-other-party-in-cure":
        ("open", "NORM-LOG-SPEC N8", "whether a ban broken by another party counts among the performances of a cure"),
    "ror-both-fulfilled-instant-axis":
        ("open", "NORM-LOG-SPEC N8", "of two fulfilled alternatives the earlier settles the cure: by the effective or by the observed instant"),
    "ror-both-answers-differ":
        ("open", "NORM-LOG-SPEC N8", "two alternatives fulfilled at one instant give different answers about the cure; the spec says that the read refuses"),
    "until-in-cure-chain":
        ("open", "NORM-LOG-SPEC N8; UNTIL-SPEC §8", "what a cure is when the remedy is a part with an ending of its own"),
    "barrier-in-cure-chain":
        ("open", "NORM-LOG-SPEC N8", "what a cure is when the remedy is an EVERY ... ONCE ALL HAVE"),
    "barrier-member-failed-cure":
        ("open", "NORM-LOG-SPEC N8", "what a cure is for one member of a group, whose LEST belongs to the group"),
    "barrier-letgo":
        ("open", "EVERY.md", "what the log says of the members let go when the group has failed (EVERY.md says that they are let go)"),
    "until-barrier-dropped":
        ("open", "UNTIL-SPEC §2", "what a group comes to when an ending dropped some of its members"),
    "until-compound-decided-at-ending":
        ("open", "UNTIL-SPEC §2, §8", "whether a RAND or ROR inside the part is decided because an ending dropped what was left in it"),
    "expires-remedy-of-the-last-day":
        ("open", "UNTIL-SPEC §1.7, Q1", "whether a failure on the last day itself is an earlier failure, so that its remedy is kept; read here as: it is"),
    "remedy-let-go-before-the-ending":
        ("open", "UNTIL-SPEC §1.7, Q13; consequences.md, RAND and ROR", "a remedy in a RAND that was lost before the ending, as a side of an ROR with another side left: consequences.md says that the RAND was dropped then, with what was open in it, and UNTIL-SPEC §2 rule 4 keeps a remedy for an earlier failure (open, Q13); read here as the page reads it: it was dropped, so the ending finds nothing to keep"),
    "expires-remedy-with-no-date":
        ("open", "UNTIL-SPEC §1.7, Q12", "a remedy with no date, owed for a failure in the part, when the last day is over: whether it is kept with no end or fell due on that day; read here as: it is kept"),
    "expires-ror-side-due-that-day":
        ("open", "UNTIL-SPEC §1.7, Q2 and Q3", "a duty with no date in an ROR, beside a side that is due on the last day or has no date: whether it is due on that day too; read here as: it is, whether or not the other side has a remedy"),
    "expires-ror-compound-side":
        ("open", "UNTIL-SPEC §1.7, Q4", "a duty with no date in an ROR, beside a RAND or a group of which one part is due by the last day and one later: whether that side is open after the day; read here as: it is not"),
    "expires-ror-ban-or-permission-no-date":
        ("open", "UNTIL-SPEC §1.7, Q5", "a ban or a permission with no date as one side of an ROR, beside a duty with no date or one due on the last day (legalese/l4-ide#1502)"),
    "expires-ror-inner-later-day":
        ("open", "UNTIL-SPEC §1.7, Q6", "a side of an ROR is an EXPIRES with a later day round a duty with no date: which of the two days is that duty's"),
    "expires-ror-undated-with-a-remedy":
        ("open", "UNTIL-SPEC §1.7, Q10", "a duty with no date in an ROR, beside a side open after the last day, that has a remedy of its own: whether it fails to the remedy or is dropped; read here as: it fails to it"),
    "expires-ror-round-the-heading":
        ("open", "UNTIL-SPEC §6.1, last point", "the other side of the ROR stands outside the part that ends, so the last day does not end it: whether it spares the duty with no date"),
    "notice-when-done-before-a-fixed-day":
        ("open", "UNTIL-SPEC §1.7, §6.3 rule 11", "a notice given when everything is done, in a heading that also has a fixed last day that something follows: §1.7 says that the notice ends the part, rule 11 that it ends nothing"),
    "second-notice-while-one-stands":
        ("open", "UNTIL-SPEC §1.7, Q7; §6.3 rule 11", "a notice given when everything is done, while an earlier notice stands and something follows its last day: whether it counts; read here as rule 11 says: it does"),
    "expires-follow-sees-revealing-event":
        ("open", "UNTIL-SPEC §2 rule 3, §6.1", "whether what follows a last day is offered the event that shows that the day is over"),
    "notice-tie-across-lines":
        ("open", "UNTIL-SPEC §2.1, §6.3 rule 5", "two notice lines name one last day: §2.1 takes the line written first, rule 5 the notice given first"),
    "dropped-alt-positive-fate-after-settle":
        ("open", "NORM-LOG-SPEC N18", "whether PERFORMED, EXERCISED, LAPSED, KEPT and VIOLATED count what a side of an ROR did before it was dropped"),
    "dropped-alt-positive-fate-asof-before-settle":
        ("open", "NORM-LOG-SPEC N18", "the same, asked as of an instant before the ROR was settled"),
    # -- the documents decide the point and record that l4 does otherwise ("recorded")
    "until-line-read-after-breach-known-8":
        ("recorded", "UNTIL-SPEC §8", "OUTSTANDING, UNCURED or REPAIRED in an ending line after a breach: §8 lists two cases in which l4 says yes and N13 says no"),
    "barrier-state-layer-known-gap":
        ("recorded", "NORM-LOG-SPEC N8, 'Not built'", "what a group's own deadline arms is logged at that deadline, not at the event that showed it (legalese/l4-ide#1445)"),
    # -- a known difference, with a row in known.json ("pending")
    "expires-ror-undated-with-later-side":
        ("pending", "UNTIL-SPEC §6.1, last point", "a duty with no date in an ROR of which another side is open after the last day is dropped; l4 fails it (legalese/l4-ide#1481)"),
    "expires-let-go-in-a-lost-rand":
        ("pending", "UNTIL-SPEC §6.1, the table", "a duty due on the last day itself, in a RAND beside a duty with no date, as a side of an ROR whose other side is due that day, has failed; l4 leaves it armed (legalese/l4-ide#1490)"),
    "expires-remedy-in-a-lost-rand":
        ("pending", "UNTIL-SPEC §2, rule 4; §6.1", "a remedy that is still owed on the last day is kept; l4 loses it in a RAND, as a side of an ROR with another side left, where another member of the RAND has no date or fails on that day (legalese/l4-ide#1509)"),
    "until-remedy-in-a-failed-choice":
        ("pending", "UNTIL-SPEC §2, rules 2 and 4", "a remedy that is still owed when a breached part ends is kept; l4 drops it in a RAND, as a side of an ROR whose sides failed at one instant (legalese/l4-ide#1515)"),
    "settled-after-the-ending":
        ("pending", "NORM-LOG-SPEC N18", "an ROR that is settled after its part has ended, by a remedy that was kept: the reads skip the side that lost; l4 still counts it where something follows the ending or that side had failed for good (legalese/l4-ide#1508)"),
}


class Flags(set):
    pass


class NormI:
    __slots__ = ("e", "modal", "party", "act", "arg", "a", "oa", "deadline", "origin", "parent",
                 "encl", "fate", "feff", "fobs", "cont", "dead", "skipped", "alt", "ident", "probe",
                 "armed_eff", "barrier", "tag", "untils", "pib", "kept", "met")

    def __init__(self, e, a, oa, origin, parent, encl, ident, alt):
        self.e = e
        self.modal = e["modal"]
        self.party = e["party"]
        self.act = e["act"]
        self.arg = e["arg"]
        self.a = a            # arming clock (effective instant of the armed entry)
        self.oa = oa          # observed instant of the armed entry
        w = e["within"]
        self.deadline = None if w is None else a + w
        self.origin = origin  # ROOT | HENCE | LEST
        self.parent = parent
        self.encl = encl      # tuple of CompI enclosing this norm
        self.fate = None      # performed|failed|violated|kept|exercised|lapsed
        self.feff = None
        self.fobs = None
        self.cont = None
        self.dead = False     # no more events are offered (dropped)
        self.skipped = False  # None/False, or the instant of the settle that dropped its ROR alternative
        self.alt = alt        # tuple of (CompI, side) of ROR alternatives it sits in
        self.ident = ident
        self.probe = False
        self.barrier = None
        self.tag = set()
        self.untils = ()      # the UNTIL parts that this norm stands in (as part of the part or of a remedy that it left)
        self.pib = None       # the party in breach whose failure armed the remedy chain this norm is in
        self.kept = False     # a remedy that an ending kept
        self.met = False      # an event has been offered to it: l4 has then worked out whose it is

    def live(self):
        return self.fate is None and not self.dead


class TermI:
    __slots__ = ("kind", "clock", "obs", "via_failure")

    def __init__(self, kind, clock, obs, via_failure=False):
        self.kind = kind
        self.clock = clock
        self.obs = obs
        self.via_failure = via_failure


class CompI:
    __slots__ = ("op", "l", "r", "decided", "dobs", "dkind", "breach_eff", "ident", "neutral", "after_end")

    def __init__(self, op, ident):
        self.op = op
        self.l = None
        self.r = None
        self.decided = False
        self.dobs = None
        self.dkind = None
        self.breach_eff = None
        self.ident = ident
        self.neutral = None


class BarrierI:
    """EVERY ... ONCE ALL HAVE: one join over the members' acts; HENCE once at the last act, LEST once at
    the earliest failure (EVERY.md, 'The join line')."""
    op = "ALL"
    deadline = None

    def __init__(self, e, ident):
        self.e = e
        self.members = []
        self.joined = None
        self.jobs = None
        self.failed = None
        self.fobs = None
        self.decided = False
        self.dobs = None
        self.dkind = None
        self.breach_eff = None
        self.ident = ident


class UntilI:
    """UNTIL-SPEC.md: a part that an ending line may end.  Not a join of its own (the spec says an ending line is a power, not a norm)."""
    op = "UNTIL"

    def __init__(self, e, ident):
        self.e = e
        self.ident = ident
        self.lines = e["lines"]
        self.hence = e.get("hence")
        self.part = None
        self.ended = None       # the instant of the act that ended it
        self.line = None
        self.follow = None
        self.encl = ()
        self.alt = ()
        self.decided = False
        self.dobs = None
        self.start = 0          # the clock at which the part began
        self.outer = ()         # the UNTIL parts that this one stands in
        self.notices = {}       # line index -> [{"t","day","withdrawn"}]  (UNTIL-SPEC §6.2, §6.3)
        self.cstat = None


class State:
    def __init__(self):
        self.norms = []
        self.comps = []
        self.n = 0
        self.flags = Flags()
        self.settles = []      # (ror, loser_side, instant)
        self.t = 0
        self.horizon = 0
        self.ctx_untils = ()
        self.untils = []
        self.stampchg = {}     # stamp -> idents of norms / compounds that the events at that stamp wrote or decided
        self.cur_prev = frozenset()
        self.skipev = set()
        self.after_end_new = set()
        self.undated_read = set()       # duties with no date whose ROR has been looked at for their last day
        self.undated_spared = set()     # ... those of them that another side spares, for the flag of #1481
        self.undated_skipped = set()    # ... and the same again, unless that rule is made wrong
        self.undated_beside = set()     # duties due on the same day in a RAND with one of those
        self.remedy_beside = set()      # remedies owed in a RAND with one of those (for the flag of #1509)
        self.remedy_let_go = set()      # remedies let go with a RAND that was lost while another side of its ROR was open
        self.remedy_1509, self.remedy_1515 = set(), set()      # the remedies that l4 loses at an ending, and the failures that they stand after
        self.let_go = set()             # duties due on the last day in a RAND that is lost that day (the flag of #1490)
        self.lost_late = {}             # norms of a side that lost its ROR after the part had ended, and the instant of the settle (the flag of #1508)


def mkterm(e, clock, obs, via_failure):
    return TermI(e["kind"], clock, obs, via_failure)


def instantiate(st, e, a, obs, origin, parent, encl, alt, via_failure=False):
    """Create the instance of expression e, armed at clock a, observed at obs."""
    if e["t"] == "ref":
        return instantiate(st, st.defs[e["name"]], a, obs, origin, parent, encl, alt, via_failure)
    if e["t"] == "every":
        if e["kind"] == "fork":
            # the members run as the sides of a RAND (consequences.md); each has its own HENCE and LEST
            tree = model.member_norm(e, e["members"][-1])
            for mb in reversed(e["members"][:-1]):
                tree = {"t": "comp", "op": "RAND", "l": model.member_norm(e, mb), "r": tree}
            return instantiate(st, tree, a, obs, origin, parent, encl, alt, via_failure)
        b = BarrierI(e, st.n)
        st.n += 1
        st.comps.append(b)
        b.encl, b.alt, b.origin, b.parent = encl, alt, origin, parent
        b.untils = st.ctx_untils
        b.dropped = False
        b.deadline = (a + e["jwithin"]) if e.get("jwithin") else None
        ne = encl + (b,)
        for mb in e["members"]:
            n = instantiate(st, model.member_norm(e, mb), a, obs, origin, parent, ne, alt)
            n.barrier = b
            b.members.append(n)
        return b
    if e["t"] == "term":
        return mkterm(e, a, obs, via_failure)
    if e["t"] == "until":
        u = UntilI(e, st.n)
        st.n += 1
        st.untils.append(u)
        u.encl, u.alt = encl, alt
        u.start = a
        saved = st.ctx_untils
        u.outer = saved
        st.ctx_untils = saved + (u,)
        n0, c0 = len(st.norms), len(st.comps)
        u.part = instantiate(st, e["part"], a, obs, origin, parent, encl, alt, via_failure)
        st.ctx_untils = saved
        for i, ln in enumerate(u.lines):
            if ln.get("kind") == "exp_on" and ln["on"] < a and "expires_over_at_start_ignored" not in MUT:
                # UNTIL-SPEC §6.1: a day fixed at the start that is over before the part begins ends it there: nothing in it is owed, nothing follows
                for n in st.norms[n0:]:
                    n.fate, n.feff, n.fobs = "dropped", a, obs
                    n.cont = None
                for b in st.comps[c0:]:
                    if isinstance(b, BarrierI):
                        b.dropped = True
                u.ended, u.line = a, ln
                break
        return u
    if e["t"] == "comp":
        c = CompI(e["op"], st.n)
        st.n += 1
        st.comps.append(c)
        ne = encl + (c,)
        c.l = instantiate(st, e["l"], a, obs, origin, parent, ne, alt + ((c, "l"),) if e["op"] == "ROR" else alt, via_failure)
        c.r = instantiate(st, e["r"], a, obs, origin, parent, ne, alt + ((c, "r"),) if e["op"] == "ROR" else alt, via_failure)
        return c
    n = NormI(e, a, obs, origin, parent, encl, st.n, alt)
    n.untils = st.ctx_untils
    st.n += 1
    st.norms.append(n)
    return n


def inst(st, e, a, obs, origin, parent, encl, alt, via_failure=False, untils=()):
    """A continuation armed by a fate of `parent`: it stands in the same UNTIL parts, and in a remedy chain it is kept."""
    saved = st.ctx_untils
    st.ctx_untils = parent.untils if parent is not None else untils
    n0 = len(st.norms)
    x = instantiate(st, e, a, obs, origin, parent, encl, alt, via_failure)
    st.ctx_untils = saved
    if parent is not None:
        for n in st.norms[n0:]:
            n.kept = parent.kept
            n.pib = parent.party if origin == "LEST" else parent.pib
    return x


# ------------------------------------------------------------------ status

def status(x):
    """live status of an instance: 'ful' | 'breach' | 'open'."""
    if isinstance(x, TermI):
        return "ful" if x.kind == "FULFILLED" else "breach"
    if isinstance(x, NormI):
        if x.fate is None:
            return "open"
        if x.fate == "dropped":
            return "ful"          # what an ending dropped is gone (UNTIL-SPEC.md case 1: the delivery was dropped, FULFILLED)
        return status(x.cont)
    if isinstance(x, UntilI):
        if x.ended is None:
            sp = status(x.part)
            if sp == "ful" and pending_follow_day(x):
                return "open"          # UNTIL-SPEC §1.7, §6.1: a part with a last day that something follows is not over before that day, though all in it is done
            return sp
        sp = status(x.part)
        sf = status(x.follow) if x.follow is not None else "ful"
        if "breach" in (sp, sf):
            return "breach"
        return "ful" if sp == "ful" and sf == "ful" else "open"
    if x.decided:
        return x.dkind
    if x.op == "ALL":
        if x.joined is not None:
            return status(x.joined)
        if x.failed is not None:
            return status(x.failed)
        if any(m.fate == "dropped" for m in x.members):
            return "ful"         # the members an ending dropped are gone; the spec does not say what the group comes to
        return "open"
    sl, sr = status(x.l), status(x.r)
    neutral = getattr(x, "neutral", None)
    if neutral == "l":
        return sr          # UNTIL-SPEC §2 (assumed): in an ROR where one side is damages for its own earlier failure and the other was still open, the open side is dropped and the damages kept
    if neutral == "r":
        return sl
    if x.op == "RAND":
        if "breach" in (sl, sr):
            return "breach"
        if sl == "ful" and sr == "ful":
            return "ful"
        return "open"
    if "ful" in (sl, sr):
        return "ful"
    if sl == "breach" and sr == "breach":
        return "breach"
    return "open"


def follows(u, ln):
    """Is there something that follows this ending line?"""
    return ln.get("hence") or (u.hence and len(u.lines) == 1)


def pending_follow_day(u):
    if "ful_part_ignores_day" in MUT:
        return False
    for i, ln in enumerate(u.lines):
        k = ln.get("kind", "act")
        has = follows(u, ln)
        if k in ("exp_on", "exp_after") and has:
            return True
        if k == "notice" and has and any(not nt["withdrawn"] for nt in u.notices.get(i, [])):
            return True
    return False


def status_asof(x, d, key="fobs"):
    """status of an instance as at instant d, from the fates observed at or before d."""
    if isinstance(x, TermI):
        return "ful" if x.kind == "FULFILLED" else "breach"
    if isinstance(x, NormI):
        o = getattr(x, key)
        if x.fate is None or o is None or o > d:
            return "open"
        if x.fate == "dropped":
            return "ful"
        return status_asof(x.cont, d, key)
    if isinstance(x, UntilI):
        return status_asof(x.part, d, key)
    if x.op == "ALL":
        if x.joined is not None and x.jobs <= d:
            return status_asof(x.joined, d, key)
        if x.failed is not None and x.fobs <= d:
            return status_asof(x.failed, d, key)
        return "open"
    sl, sr = status_asof(x.l, d, key), status_asof(x.r, d, key)
    if x.op == "RAND":
        if "breach" in (sl, sr):
            return "breach"
        if sl == "ful" and sr == "ful":
            return "ful"
        return "open"
    if "ful" in (sl, sr):
        return "ful"
    if sl == "breach" and sr == "breach":
        return "breach"
    return "open"


def subtree_norms(x, acc=None):
    if acc is None:
        acc = []
    if isinstance(x, NormI):
        acc.append(x)
        if x.cont is not None:
            subtree_norms(x.cont, acc)
    elif isinstance(x, UntilI):
        subtree_norms(x.part, acc)
        if x.follow is not None:
            subtree_norms(x.follow, acc)
    elif isinstance(x, BarrierI):
        for mb in x.members:
            subtree_norms(mb, acc)
        for c in (x.joined, x.failed):
            if c is not None:
                subtree_norms(c, acc)
    elif isinstance(x, CompI):
        subtree_norms(x.l, acc)
        subtree_norms(x.r, acc)
    return acc


def breach_obs(x):
    """observed instant at which an instance became a breach."""
    if isinstance(x, TermI):
        return x.obs if x.kind == "BREACH" else None
    if isinstance(x, NormI):
        return breach_obs(x.cont) if (x.fate is not None and x.fate != "dropped") else None
    if isinstance(x, UntilI):
        return breach_obs(x.part)
    if isinstance(x, BarrierI):
        return breach_obs(x.failed) if x.failed is not None else None
    be = breach_eff(x)
    if be is None:
        return None
    sides = [y for y in (x.l, x.r) if breach_eff(y) is not None and (x.op == "RAND" and breach_eff(y) == be or x.op == "ROR" and breach_eff(y) == be)]
    obs = [breach_obs(y) for y in sides if breach_obs(y) is not None]
    return min(obs) if obs else None


def ror_anchor_early(x, d, depth=0):
    """Is there, on the way down the breaching parts of x, a breached ROR whose anchor (first-shown decisive
    failure) was observed at or before d although the ROR's last failure was shown after d?"""
    if depth > 12:
        return False
    if isinstance(x, UntilI):
        return False
    if isinstance(x, NormI):
        return x.fate is not None and x.fate != "dropped" and ror_anchor_early(x.cont, d, depth + 1)
    if isinstance(x, BarrierI):
        return x.failed is not None and ror_anchor_early(x.failed, d, depth + 1)
    if isinstance(x, CompI):
        if x.op == "ROR" and x.decided and x.dkind == "breach" and x.dobs > d:
            ao = breach_obs(x)
            if ao is not None and ao <= d:
                return True
        be = breach_eff(x)
        return any(status(y) == "breach" and breach_eff(y) is not None and (be is None or True) and ror_anchor_early(y, d, depth + 1)
                   for y in (x.l, x.r))
    return False


def breach_eff(x):
    """effective instant at which an instance became a breach (None if not)."""
    if isinstance(x, TermI):
        return x.clock if x.kind == "BREACH" else None
    if isinstance(x, NormI):
        return breach_eff(x.cont) if (x.fate is not None and x.fate != "dropped") else None
    if isinstance(x, UntilI):
        return breach_eff(x.part)
    if isinstance(x, BarrierI):
        if x.failed is not None:
            return breach_eff(x.failed)
        return breach_eff(x.joined) if x.joined is not None else None
    sl, sr = breach_eff(x.l), breach_eff(x.r)
    if x.op == "RAND":
        v = [y for y in (sl, sr) if y is not None]
        return min(v) if v else None
    if sl is not None and sr is not None:
        return max(sl, sr)
    return None


# ------------------------------------------------------------------ events

def matches(n, ev):
    return (ev["k"] == "act" and ev["p"] == n.party and ev["a"] == n.act and ev["arg"] == n.arg)


def guard_ok(st, n, t):
    """PROVIDED <read>: the read is asked at the instant of the event (THE TIME OF THE ACTION) or AS OF an
    instant, from the log as it stands when the guard is reached: everything written at earlier events and
    at this event's settling, and nothing a sibling writes while matching this same event (N19)."""
    g = n.e.get("guard")
    if not g:
        return True
    if g["asof"] is not None and g["asof"] > t:
        st.flags.add("guard-asof-in-future")   # the run is refused by name: not modelled
        return False
    pr = {"word": g["word"], "pat": g["pat"], "asof": g["asof"]}
    if stamp_dependent(st, pr, st.cur_prev):
        st.flags.add("same-stamp-second-event")      # the oracle's reading of events at one stamp (assumed)
    v, fl = read(st, pr, t)
    st.flags |= fl
    return (not v) if g.get("neg") else v


def lapse(st, n, D, t):
    if n.modal in ("MUST", "DO"):
        n.fate, n.feff, n.fobs = "failed", D, t
        if "lest_event_clock" in MUT:
            clk = t
        else:
            clk = D
        n.cont = inst(st, n.e["lest"], clk, t, "LEST", n, n.encl, n.alt, via_failure=True)
    elif n.modal == "MAY":
        n.fate, n.feff, n.fobs = "lapsed", D, t
        n.cont = inst(st, n.e["lest"], D, t, "LEST", n, n.encl, n.alt, via_failure=False)
    else:  # SHANT: the window closed without the act: kept; HENCE counts from the window's end
        n.fate, n.feff, n.fobs = "kept", D, t
        if n.kept and n.party == n.pib:
            n.cont = TermI("FULFILLED", D, t)      # the party in breach has done what the remedy asked: it leads to nothing (UNTIL-SPEC §2, rule 4)
        else:
            n.cont = inst(st, n.e["hence"], D, t, "HENCE", n, n.encl, n.alt)


def perform(st, n, t):
    if n.modal in ("MUST", "DO"):
        n.fate, n.feff, n.fobs = "performed", t, t
        if n.kept and n.party == n.pib and "until_repair_revives" not in MUT:
            n.cont = TermI("FULFILLED", t, t)      # a repair, once done, leads to nothing (UNTIL-SPEC §2, rule 4)
        else:
            n.cont = inst(st, n.e["hence"], t, t, "HENCE", n, n.encl, n.alt)
    elif n.modal == "MAY":
        n.fate, n.feff, n.fobs = "exercised", t, t
        if n.kept and n.party == n.pib:
            n.cont = TermI("FULFILLED", t, t)
        else:
            n.cont = inst(st, n.e["hence"], t, t, "HENCE", n, n.encl, n.alt)
    else:  # SHANT broken
        n.fate, n.feff, n.fobs = "violated", t, t
        n.cont = inst(st, n.e["lest"], t, t, "LEST", n, n.encl, n.alt, via_failure=True)


def drop_subtree(x, skip, t=None):
    for n in subtree_norms(x):
        if n.fate is None:
            n.dead = True
        if skip:
            n.skipped = t if t is not None else 0


def drop_losing_side(st, c, side, t):
    """NORM-LOG-SPEC N18: once an ROR is settled the reads skip the side that lost."""
    lost = c.l if side == "l" else c.r
    late = side in getattr(c, "after_end", ())
    if late:
        st.lost_late.update((n.ident, t) for n in subtree_norms(lost))
    drop_subtree(lost, not (late and "ended_choice_hides_nothing" in MUT), t)
    st.settles.append((c, side, t))


def resolve(st, t, final=True):
    """Look at the compounds as at the end of a step; settle ROR choices."""
    changed = True
    while changed:
        changed = False
        for c in reversed(st.comps):
            if c.decided:
                continue
            if isinstance(c, BarrierI) and barrier_update(st, c, t):
                changed = True
            s = status(c)
            if s == "open":
                continue
            c.decided = True
            c.dkind = s
            c.dobs = t
            changed = True
            if s == "breach":
                c.breach_eff = breach_eff(c)
            if c.op == "ROR" and s == "ful":
                fl, fr = status(c.l) == "ful", status(c.r) == "ful"
                # only the fulfilment of an alternative settles an ROR (N18); a side that is "fulfilled" because an ending dropped what was in it does not,
                # and an ending hides nothing that happened before it
                gone_l, gone_r = [any(m.fate == "dropped" for m in subtree_norms(x)) for x in (c.l, c.r)]
                if (fl and gone_l and status(c.r) == "open") or (fr and gone_r and status(c.l) == "open"):
                    st.flags.add("until-compound-decided-at-ending")      # whether such a side lets go what is still open on the other is not written
                fl, fr = fl and not gone_l, fr and not gone_r
                if fl and not fr:
                    drop_losing_side(st, c, "r", t)
                elif fr and not fl:
                    drop_losing_side(st, c, "l", t)
                elif fl and fr:
                    pass


def barrier_update(st, b, t):
    """The join: fails at the earliest failed member's instant, is released at the last act."""
    if b.joined is not None or b.failed is not None:
        return False
    fails = [m for m in b.members if m.fate in ("failed", "violated", "lapsed")]
    if fails:
        D = min(m.feff for m in fails)
        b.failed = inst(st, b.e["lest"], t if "barrier_lest_event_clock" in MUT else D, t, "LEST", None, b.encl, b.alt, via_failure=True, untils=b.untils)
        b.fobs = t
        for m in b.members:
            if m.fate is None:
                if "barrier_no_letgo" not in MUT:
                    m.dead = True        # "the members still waiting are let go" (EVERY.md, assumed 24 Dec 2026)
                m.tag.add("barrier-letgo")
        return True
    if all(m.fate == "performed" for m in b.members):
        J = max(m.feff for m in b.members)
        b.joined = inst(st, b.e["hence"], (min(m.feff for m in b.members) if "barrier_join_first" in MUT else J), t, "HENCE", None, b.encl, b.alt, untils=b.untils)
        b.jobs = t
        return True
    return False


def drop_lost(st, instant):
    """NORM-LOG-SPEC N20, as built: 'A side that is lost has its waiting duties let go at the
    first instant after the one it was lost at, where before they still took the event that
    showed it.'  A side of an undecided ROR is lost when it can only end in breach (a RAND
    with a breached part is lost, though it may still have open parts); it is dropped when
    the other side is still open."""
    if "lost_side_never_dropped" in MUT:
        return
    for c in st.comps:
        if c.decided or c.op != "ROR":
            continue
        for side, other in ((c.l, c.r), (c.r, c.l)):
            if status(side) == "breach" and status(other) == "open":
                be = breach_eff(side)
                if be is not None and be < instant:
                    for n in subtree_norms(side):
                        if n.live():
                            n.dead = True
                            if is_remedy(n):
                                st.remedy_let_go.add(n.ident)


def is_remedy(n, u=None):
    """UNTIL-SPEC §2, rule 4: what stands after a LEST of a failure of the part, and what it leads to up to the point where the party in breach
    has done what it asks.  What follows a MAY that merely lapsed is no remedy.  "A failure from before c began does not count" (assumed,
    §2): relative to the part u, the failing duty has to be inside u."""
    if n.origin == "LEST":
        p = n.parent
        if p is None:
            return True                  # a barrier's LEST
        if u is not None and u not in p.untils:
            return False
        return p.fate in ("failed", "violated")
    if n.origin == "HENCE":
        p = n.parent
        return p is not None and p.fate in ("performed", "exercised") and is_remedy(p, u) and (p.party != p.pib and "until_claim_dropped" not in MUT)
    return False


def chain_of(n):
    while n is not None:
        yield n
        n = n.parent


def with_its_failures(n):
    """A remedy, and what stands above it up to the first of the failures that it stands after."""
    chain = list(chain_of(n))
    last = max((i for i, m in enumerate(chain) if m.fate in ("failed", "violated")), default=0)
    return chain[:last + 1]


def in_a_choice(n):
    """The compounds round n from its outermost ROR inwards."""
    comps = [c for c in n.encl if isinstance(c, CompI)]
    first = next((i for i, c in enumerate(comps) if c.op == "ROR"), len(comps))
    return comps[first:]


def remedy_that_l4_loses(st, n, u):
    """Which known difference a remedy that the ending of u keeps falls under: the issue's number, or None."""
    if n.ident in st.remedy_beside:
        return 1509                          # beside a duty with no date, which l4 fails on the last day, and the RAND with it
    inside = comps_of(u.part)
    comps = [c for c in n.encl if isinstance(c, CompI) and any(c is x for x in inside)]
    comps = comps[next((i for i, c in enumerate(comps) if c.op == "ROR"), len(comps)):]
    if not any(c.op == "RAND" and status(c) == "breach" for c in comps):
        return None
    if status(comps[0]) != "breach":
        return 1509                          # the RAND is lost on the last day itself: lost earlier, it would have been dropped by now (drop_lost)
    return 1515 if breach_eff(comps[0].l) == breach_eff(comps[0].r) else None


def failed_at(n, u):
    """When the part u saw the first of the failures that a remedy stands after."""
    first = None
    while n is not None:
        p = n.parent
        if n.origin == "LEST" and p is not None and u in p.untils:
            first = p.feff
        n = p
    return first


def lapse_armed(n):
    p = n.parent
    return p is not None and p.fate in ("failed", "lapsed", "kept")


def cur_L(u):
    """The last day that stands for the part u: the least over its EXPIRES lines and its notices that count and are not withdrawn
    (UNTIL-SPEC §1.3, §2.1, §6.3 rules 1, 5, 6).  Of two on one day the line written first, then the notice given first.  Returns (L, line index, notice index)."""
    best = None
    given = {}
    for i, ln in enumerate(u.lines):
        k = ln.get("kind", "act")
        dx = 1 if "expires_last_day_exclusive" in MUT else 0
        ti = -i if "ties_last_line" in MUT else i
        if k == "exp_on":
            keys = [(ln["on"] - dx, ti, 0)]
        elif k == "exp_after":
            keys = [((0 if "after_from_zero" in MUT else u.start) + ln["n"] - dx, ti, 0)]
        elif k == "notice":
            keys = []
            for j, nt in enumerate(u.notices.get(i, [])):
                if nt["withdrawn"]:
                    continue
                dn = 1 if "notice_day_exclusive" in MUT else 0
                L_ = (nt["day"] if ln["expr"] == "on" else nt["t"] + ln["n"]) - dn
                if "notice_latest_day" in MUT:
                    L_ = -L_
                keys.append((L_, ti, -j if "notice_tie_last_given" in MUT else j))
                given[keys[-1]] = nt["t"]
        else:
            keys = []
        for key in keys:
            if "notice_tie_by_time" in MUT and given and all(l.get("kind") == "notice" for l in u.lines):
                # the other reading of a tie across lines: the notice given first counts, not the line written first
                if best is None or (key[0], given.get(key, 0), key[1], key[2]) < (best[0], given.get(best, 0), best[1], best[2]):
                    best = key
                continue
            if best is None or key < best:
                best = key
    if best is not None and "notice_latest_day" in MUT and any(l.get("kind") == "notice" for l in u.lines) and not any(l.get("kind") in ("exp_on", "exp_after") for l in u.lines):
        best = (-best[0], best[1], best[2])
    return best


def virt_deadline(st, n):
    """The last day is the deadline of whatever has none (UNTIL-SPEC §0, §6.1), except what follows from an earlier failure (kept without a date), and what
    arises only because the last day is over."""
    if n.deadline is not None:
        return n.deadline
    if n.probe or not n.untils or "no_virtual_deadline" in MUT or (n.modal not in ("MUST", "DO") and not (n.modal == "SHANT" and "expires_ban_lapses" in MUT)) or n.ident in st.undated_skipped:
        return None
    Ls = []
    for u in n.untils:
        if u.ended is None:
            c = cur_L(u)
            if c is not None and not is_remedy(n, u):
                Ls.append(c[0])
    if not Ls:
        return None
    L = min(Ls)
    if lapse_armed(n) and n.a >= L and "late_armed_gets_deadline" not in MUT:
        return None                      # "a duty with no date that arises only because the last day is over never starts" (§6.1)
    return L


def eff_deadline(st, n):
    return virt_deadline(st, n)


def open_after(st, x, D, unsure, any_part=False):
    """Is a side of an ROR open after the last day D (UNTIL-SPEC §6.1, last point)?  Asked before anything that is due at D is told.
    What a compound side has to be is open (§1.7, Q4): here a RAND or a group is open when each part still waiting is, and with any_part when one of them is.
    unsure collects the flags of the other open questions."""
    if isinstance(x, TermI):
        return False
    if isinstance(x, NormI):
        if x.fate is not None:
            return x.fate != "dropped" and open_after(st, x.cont, D, unsure, any_part)
        if x.dead:
            return False
        if x.modal not in ("MUST", "DO"):
            if x.deadline is None and not any(is_remedy(x, u) for u in x.untils):
                unsure.add("expires-ror-ban-or-permission-no-date")
            return x.deadline is None or x.deadline > D
        if x.deadline is not None:
            return x.deadline > D
        due = virt_deadline(st, x)           # none for a duty that an earlier failure left owing: it is kept (§6.1), so that side is left
        if due is not None and due <= D and later_day_of_its_own(x, D):
            unsure.add("expires-ror-inner-later-day")
        return due is None or due > D
    if isinstance(x, BarrierI):
        if x.joined is not None or x.failed is not None:
            return open_after(st, x.joined if x.joined is not None else x.failed, D, unsure, any_part)
        if x.dropped or (x.deadline is not None and x.deadline <= D):
            return False
        return all_open_after(st, x.members, D, unsure, any_part)
    if isinstance(x, UntilI):                # by its part; once it has ended, by what was kept and what follows
        return all_open_after(st, [x.part] + ([x.follow] if x.follow is not None else []), D, unsure, any_part)
    if x.op == "RAND":
        return all_open_after(st, [x.l, x.r], D, unsure, any_part)
    return any([status(y) == "open" and open_after(st, y, D, unsure, any_part) for y in (x.l, x.r)])


def all_open_after(st, parts, D, unsure, any_part):
    if any(status(y) == "breach" for y in parts):
        return False
    found = [open_after(st, y, D, unsure, any_part) for y in parts if status(y) == "open"]
    return any(found) if any_part else bool(found) and all(found)


def later_day_of_its_own(n, D):
    return any(u.ended is None and cur_L(u) is not None and cur_L(u)[0] > D for u in n.untils)


def read_choices(st, due, D, ending):
    """UNTIL-SPEC §6.1, last point: a duty with no date in an ROR is a breach on the last day only if no other side is left, and is dropped otherwise.
    Read before what is due at D is told, so that the order in which the sides are written changes nothing.  `ending`: the parts whose last day is D."""
    if not ending:
        return
    for n in due:
        if n.modal not in ("MUST", "DO") or n.ident in st.undated_read:
            continue
        st.undated_read.add(n.ident)
        spared, sure, doubts = False, False, set()
        for c, side in n.alt:
            other, unsure = (c.r if side == "l" else c.l), set()
            if c.decided or status(other) != "open":
                continue                      # that side is not left
            is_open = open_after(st, other, D, unsure)
            if n.deadline is not None:
                unsure &= {"expires-ror-ban-or-permission-no-date"}      # a duty due on the day fails, whatever the other side is
            else:
                if later_day_of_its_own(n, D):
                    unsure.add("expires-ror-inner-later-day")
                if is_open and not any(u in n.untils and u in x.untils for u in ending for x in subtree_norms(other)):
                    unsure.add("expires-ror-round-the-heading")          # read here as: only a side that the last day ends too can spare it
                    is_open = False
                elif is_open and n.e["lest"]["t"] != "term":
                    unsure.add("expires-ror-undated-with-a-remedy")
                    is_open = False
                elif not is_open:
                    unsure.add("expires-ror-compound-side" if open_after(st, other, D, set(), any_part=True) else "expires-ror-side-due-that-day")
                if is_open:
                    spared, sure = True, sure or not unsure
            doubts |= unsure
        if not sure:
            st.flags |= doubts
        if spared:
            st.undated_spared.add(n.ident)
            if "expires_ror_undated_breach" not in MUT:
                st.undated_skipped.add(n.ident)
            beside = [m for c in in_a_choice(n) if c.op == "RAND" for m in subtree_norms(c) if m.live()]
            st.undated_beside |= {m.ident for m in beside if m.deadline == D}
            st.remedy_beside |= {m.ident for m in beside if is_remedy(m)}


def let_go_that_day(n, due, D):
    """The shape of legalese/l4-ide#1490 that a read can see: n is due on the last day D, in a RAND with a duty that has no date and fails on D too,
    and that RAND stands in an ROR of which another side was still due that day."""
    if n.deadline is None:
        return False
    comps = in_a_choice(n)
    beside = any(m.deadline is None for c in comps if c.op == "RAND" for m in subtree_norms(c) if m in due)
    return beside and any(m.deadline == D for c, side in n.alt if not c.decided for m in subtree_norms(c.r if side == "l" else c.l) if m.live())


def comps_of(x, acc=None):
    if acc is None:
        acc = []
    if isinstance(x, CompI):
        acc.append(x); comps_of(x.l, acc); comps_of(x.r, acc)
    elif isinstance(x, UntilI):
        comps_of(x.part, acc)
    elif isinstance(x, NormI) and x.cont is not None:
        comps_of(x.cont, acc)
    return acc


def line_guard_ok(st, u, line, t):
    g = line.get("guard")
    if not g:
        return True
    if g["asof"] is not None and g["asof"] > t:
        st.flags.add("guard-asof-in-future")
        return False
    pr = {"word": g["word"], "pat": g["pat"], "asof": g["asof"]}
    if stamp_dependent(st, pr, st.cur_prev):
        st.flags.add("same-stamp-second-event")
    d = t if g["asof"] is None else g["asof"]
    v, fl = read(st, pr, t)
    st.flags |= fl
    if g["word"] in ("OUTSTANDING", "UNCURED", "REPAIRED") and (status(u.part) == "breach" or any(c.decided and c.dkind == "breach" and c.dobs <= d for c in st.comps)):
        st.flags.add("until-line-read-after-breach-known-8")    # UNTIL-SPEC §8 records that a line says yes where N13 says no
    return (not v) if g.get("neg") else v


def end_part(st, u, line, eff, obs):
    """End the part u by the line, at the instant eff (the act's own, or the last day), shown by the event at obs."""
    cstat = status(u.part)
    pend = [n for n in st.norms if n.live() and u in n.untils and not n.probe]
    if "until_deadline_day_breaches" in MUT:      # §2 rule 5 made wrong: a duty due on the day of the ending is breached, not dropped
        for n in pend:
            if n.deadline is not None and n.deadline == eff and n.modal in ("MUST", "DO"):
                lapse(st, n, n.deadline, obs)
        pend = [n for n in pend if n.live()]
    rors = [c for c in comps_of(u.part) if c.op == "ROR" and not c.decided]
    breach_party_acts = line.get("kind", "act") == "act" and line["party"] != "ANY" and any(n.kept and n.pib == line["party"] for n in pend)
    if "ending_drops_beside" in MUT:
        pend = [n for n in st.norms if n.live() and not n.probe]
    lost = {n.ident: remedy_that_l4_loses(st, n, u) for n in pend if is_remedy(n, u)}      # asked before anything is dropped
    for n in st.norms:
        if n.ident in st.remedy_let_go and is_remedy(n, u):
            for m in with_its_failures(n):
                m.tag.add("remedy-let-go-before-the-ending")
    for n in pend:
        if "until_keep_all" in MUT:
            continue
        if "expires_keep_later_duties" in MUT and line.get("kind", "act") != "act" and n.deadline is not None and n.deadline > eff and n.modal in ("MUST", "DO"):
            n.kept = True
            continue
        loses = {1509: st.remedy_1509, 1515: st.remedy_1515}.get(lost.get(n.ident))
        if loses is not None:
            loses |= {m.ident for m in with_its_failures(n)}
        wrong = (loses is st.remedy_1509 and "lost_rand_loses_its_remedy" in MUT) or (loses is st.remedy_1515 and "failed_choice_loses_its_remedy" in MUT)
        if is_remedy(n, u) and "until_keep_nothing" not in MUT and not wrong:
            if line.get("kind", "act") != "act" and failed_at(n, u) == eff:
                st.flags.add("expires-remedy-of-the-last-day")
            if line.get("kind", "act") != "act" and n.deadline is None:
                st.flags.add("expires-remedy-with-no-date")
            n.kept = True
        else:
            n.fate, n.feff, n.fobs = "dropped", eff, obs
            n.cont = None
    for b in st.comps:
        if isinstance(b, BarrierI) and u in b.untils and b.joined is None and b.failed is None:
            b.dropped = True
            if any(m.fate == "dropped" for m in b.members):
                st.flags.add("until-barrier-dropped")
    for c in rors:
        # an ROR with one side gone (all that was pending in it dropped) and the other holding kept damages: the damages decide
        sides = {}
        for nm, side in (("l", c.l), ("r", c.r)):
            ns = subtree_norms(side)
            sides[nm] = (any(m.fate == "dropped" for m in ns), any(m.kept for m in ns))
        for gone, other in (("l", "r"), ("r", "l")):
            if sides[gone][0] and not sides[gone][1] and sides[other][1]:
                c.neutral = gone
    u.ended = eff
    u.line = line
    u.cstat = cstat
    if "inner_end_kills_outer" in MUT:
        for u2 in u.outer:
            if u2.ended is None:
                u2.ended = eff
    if "inner_survives_outer" not in MUT:
        for u2 in st.untils:
            if u2 is not u and u in u2.outer and u2.ended is None:
                if not any(n.kept and n.fate is None for n in subtree_norms(u2.part)):
                    u2.ended = eff          # what stands under the heading ends, with its own last day and what follows it (§6.5)
    follow = line.get("hence") or (u.hence if len(u.lines) == 1 else None)
    for c in rors:
        c.after_end = [side for side, x in (("l", c.l), ("r", c.r)) if follow is not None or status(x) == "breach"]
    if "until_no_follow" in MUT or ("until_no_follow_after_breach" in MUT and cstat == "breach"):
        follow = None
    if "expires_no_follow_when_done" in MUT and cstat == "ful" and line.get("kind", "act") != "act":
        follow = None
    if "expires_follow_requires_open_part" in MUT and line.get("kind", "act") != "act" and cstat != "open":
        follow = None
    if follow is not None and breach_party_acts and "remedy_ending_keeps_follow" not in MUT:
        follow = None                      # UNTIL-SPEC §2 rule 4: an ending of a kept remedy that the party in breach acts on drops what follows it
    if follow is not None:
        u.follow = inst(st, follow, obs if ("expires_follow_from_event" in MUT and line.get("kind", "act") != "act") else eff, obs, "HENCE", None, u.encl, u.alt, untils=u.outer)
        for n in subtree_norms(u.follow):
            st.skipev.add(n.ident)       # the part does not see the act that ends it, nor does what follows (rule 3); a last day has no act
        if line.get("kind", "act") != "act":
            st.skipev.clear()
            st.after_end_new = getattr(st, "after_end_new", set()) | {n.ident for n in subtree_norms(u.follow)}
    return cstat


def day_still_to_come(u, t):
    """UNTIL-SPEC §1.7: a part with a fixed last day that something follows is not over before that day, even when all in it is done."""
    if "ful_part_ignores_day" in MUT:
        return False
    for ln in u.lines:
        k = ln.get("kind", "act")
        if k in ("exp_on", "exp_after"):
            L = ln["on"] if k == "exp_on" else u.start + ln["n"]
            if L >= t and (ln.get("hence") or (u.hence and len(u.lines) == 1)):
                return True
    return False


def window_open(u, line, t):
    w, a = line.get("within"), line.get("after")
    if w is None and a is None:
        return True
    lo = u.start + (a or 0)
    hi = None if w is None else (lo + w if a is not None else u.start + w)
    return t >= lo and (hi is None or t <= hi)


def cond_ok(line, ev):
    c = line.get("cond")
    if c is None or "notice_cond_ignored" in MUT:
        return True
    if "gap" in c:
        return ev["arg"] >= ev["t"] + c["gap"]
    return ev["arg"] >= c["abs"]


def notice_step(st, u, ev, t):
    """UNTIL-SPEC §6.2, §6.3: a notice that meets its condition and does not name a day already past is counted (when all in the part is done, only by rule 11's condition);
    a withdrawal takes back the notices for the day it names that are still in time."""
    for i, ln in enumerate(u.lines):
        if ln.get("kind") != "notice":
            continue
        if ev["p"] == ln["party"] and ev["a"] == ln["act"]:
            day = ev["arg"]
            if ln["expr"] == "on":
                if day is None or (day < t and "notice_past_day_counts" not in MUT) or not cond_ok(ln, ev):
                    continue
            if status(u.part) == "ful" and "notice_when_done_counts" not in MUT:
                # rule 11: when everything in the part has been done a notice ends nothing, unless an earlier notice still stands and something
                # follows its last day, which keeps the part open: then the new notice counts, by rule 5
                standing = [l2 for i2, l2 in enumerate(u.lines) if u.ended is None and any(not nt["withdrawn"] for nt in u.notices.get(i2, []))]
                if any(follows(u, l2) for l2 in standing):
                    st.flags.add("second-notice-while-one-stands")
                elif not (standing and "second_notice_needs_no_follow" in MUT):
                    if not day_still_to_come(u, t):
                        continue
                    st.flags.add("notice-when-done-before-a-fixed-day")      # read here as §1.7 says: a notice that comes before that day ends the part
            if "notice_later_replaces" in MUT:
                for nt in u.notices.get(i, []):
                    nt["withdrawn"] = True
            u.notices.setdefault(i, []).append({"t": t, "day": day, "withdrawn": False})
            if "notice_ends_now" in MUT and u.ended is None:
                end_part(st, u, ln, t, t)
        withdraw_step(st, u, i, ln, ev, t)


def withdraw_step(st, u, i, ln, ev, t):
    w = ln.get("withdraw")
    if w is None and "withdraw_without_line" in MUT and ln.get("kind") == "notice":
        w = {"party": ln["party"], "act": "withdraw", "within": 10 ** 9}
    if w and ev["p"] == w["party"] and ev["a"] == w["act"]:
        for nt in u.notices.get(i, []):
            if nt["withdrawn"] or (nt["day"] != ev["arg"] and "withdraw_takes_all" not in MUT):
                continue
            late = t > nt["t"] + w["within"]
            after_last = t > nt["day"]
            if "withdraw_any_time" in MUT:
                late = after_last = False
            if "withdraw_window_exclusive" in MUT:
                late = t >= nt["t"] + w["within"]
            if "withdraw_after_last_day_ok" in MUT:
                after_last = False
            if not late and not after_last:
                nt["withdrawn"] = True


def process_body(st, ev):
    t = ev["t"]
    st.t = max(st.t, t)
    st.horizon = max(st.horizon, t)
    st.skipev = set()
    if "withdraw_after_last_day_ok" in MUT and ev["k"] == "act":
        for u in st.untils:               # wrong on purpose: a withdrawal is read before the last days it shows to have passed are settled, so it can take back a notice whose day is over
            if u.ended is None:
                for i, ln in enumerate(u.lines):
                    if ln.get("kind") == "notice":
                        withdraw_step(st, u, i, ln, ev, t)
    # 1. settle: every deadline strictly before t lapses, earliest first; the last day of a part is over after everything dated that day
    while True:
        cands, ucands = [], []
        for n in st.norms:
            if n.live():
                d = eff_deadline(st, n)
                if d is not None and (d < t or ("deadline_exclusive" in MUT and d <= t)):
                    (cands if n.deadline is not None else ucands).append((n, d))
        bcands = [b for b in st.comps if isinstance(b, BarrierI) and b.joined is None and b.failed is None and not b.dropped
                  and b.deadline is not None and b.deadline < t]
        ecands = []
        for u in st.untils:
            if u.ended is None or ("last_day_after_act_runs" in MUT and u.line is not None and u.line.get("kind", "act") == "act" and not getattr(u, "ran_last", False)):
                c = cur_L(u)
                if c is not None and c[0] < t:
                    ecands.append((c[0], u, c))
        if not cands and not ucands and not bcands and not ecands:
            break
        if "simultaneous_lapse" in MUT and cands:
            for n, d in cands:
                lapse(st, n, n.deadline, t)
            resolve(st, t)
            continue
        D = min([d for n, d in cands] + [d for n, d in ucands] + [b.deadline for b in bcands] + [x[0] for x in ecands])
        drop_lost(st, D)
        read_choices(st, [n for n, d in cands + ucands if n.live() and d == D], D, [u for L, u, c in ecands if L == D])
        # the group's deadline is an instant like the members' own; where it is the earliest the group fails
        # at it before a member has looked at the event (N20; read here as an assumption)
        for b in [b for b in bcands if b.deadline == D]:
            if b.joined is None and b.failed is None:
                b.failed = inst(st, b.e["lest"], D, t, "LEST", None, b.encl, b.alt, via_failure=True, untils=b.untils)
                b.fobs = t
                # NORM-LOG-SPEC N8, "Not built": a norm armed by a barrier's state-layer LEST (the ONCE ... WITHIN
                # deadline) has the state deadline as its observed instant, not the revealing event's: the
                # spec itself lists the deviation from N3, so every read after such a failure is flagged
                st.flags.add("barrier-state-layer-known-gap")
                for mm in b.members:
                    if mm.fate is None:
                        if "barrier_no_letgo" not in MUT:
                            mm.dead = True
                        mm.tag.add("barrier-letgo")
        # what is due at D fails, and on a last day so does what has no date (§6.1), but for the duties that read_choices has spared
        due = [n for n, d in cands + ucands if n.live() and d == D and n.ident not in st.undated_skipped]
        if any(L == D for L, u, c in ecands):
            late = [n for n in due if let_go_that_day(n, due, D)]
            st.let_go |= {n.ident for n in late}
            if "lost_rand_lets_go_that_day" in MUT:
                for n in late:
                    n.dead = True
                due = [n for n in due if not n.dead]
        if due:
            for n in due:
                lapse(st, n, D, t)
            if "ror_settle_late" not in MUT:
                resolve(st, t)
            continue
        if any(b.deadline == D for b in bcands):
            if "ror_settle_late" not in MUT:
                resolve(st, t)
            continue
        # the endings at D, the inner part before the one round it
        for (L, u, c) in sorted(ecands, key=lambda x: -st.untils.index(x[1])):
            if L != D or (u.ended is not None and not ("last_day_after_act_runs" in MUT and u.line is not None and u.line.get("kind", "act") == "act" and not getattr(u, "ran_last", False))):
                continue
            u.ran_last = True
            ln = u.lines[c[1]]
            cstat = status(u.part)
            if cstat == "ful" and (ln.get("hence") is None and not (u.hence and len(u.lines) == 1)):
                u.ended = D                     # nothing follows: the part is FULFILLED at once and the day is not waited for
                continue
            ties = [(i2, j2) for i2, l2 in enumerate(u.lines) if l2.get("kind") == "notice" and i2 != c[1] for j2, nt in enumerate(u.notices.get(i2, []))
                    if not nt["withdrawn"] and (nt["day"] if l2["expr"] == "on" else nt["t"] + l2["n"]) == L]
            if ties and ln.get("kind") == "notice":
                st.flags.add("notice-tie-across-lines")     # §2.1 says the line written first, §6.3 rule 5 the notice given first: two readings
            end_part(st, u, ln, D, t)
        resolve(st, t)
    # 2. act: offered to every norm that was live before the act step
    drop_lost(st, t)
    ended_now = []
    if ev["k"] == "act" and "until_act_first" in MUT:
        # wrong on purpose: the part sees the act before the ending line does
        acting0 = [n for n in st.norms if n.live() and matches(n, ev) and n.a <= t and (n.deadline is None or t <= n.deadline) and not n.probe]
        acting0 = [n for n in acting0 if guard_ok(st, n, t)]
        for n in acting0:
            perform(st, n, t)
        resolve(st, t)
    if ev["k"] == "act":
        # UNTIL-SPEC §2, rules 2 and 3, and §8: an ending line looks at the act before the part does, after the deadlines the event shows
        # to have passed; the part does not see the act that ends it
        for u in list(st.untils):
            if u.ended is not None:
                continue
            notice_step(st, u, ev, t)
            if status(u.part) == "ful" and not day_still_to_come(u, t):
                continue
            if "act_ignored_with_expires" in MUT and any(l.get("kind", "act") != "act" for l in u.lines):
                continue
            for line in (reversed(u.lines) if "ties_last_line" in MUT else u.lines):
                if line.get("kind", "act") != "act":
                    continue
                if (line["party"] == "ANY" or line["party"] == ev["p"]) and line["act"] == ev["a"] and (window_open(u, line, t) or "window_ignored" in MUT) and line_guard_ok(st, u, line, t):
                    before_dec = {c.ident for c in st.comps if c.decided}
                    end_part(st, u, line, t, t)
                    ended_now.append((u, before_dec))
                    break
    for n in st.norms:
        if n.live() and not any(u is e for u in n.untils for e, _ in ended_now):
            n.met = True
    if ev["k"] == "act":
        ended_us = [u for u, _ in ended_now]
        if "until_part_sees_act" in MUT:
            ended_us = []
        acting = [n for n in st.norms if n.live() and matches(n, ev) and n.a <= t
                  and (n.deadline is None or t <= n.deadline) and not n.probe and not any(u in ended_us for u in n.untils)
                  and n.ident not in st.skipev
                  and not ("part_blind_to_notice" in MUT and any(l.get("kind") == "notice" and l["party"] == ev["p"] and l["act"] == ev["a"] for u in st.untils if u.ended is None and u in n.untils for l in u.lines))]
        newly = getattr(st, "after_end_new", set())
        if any(n.ident in newly for n in acting):
            st.flags.add("expires-follow-sees-revealing-event")
        st.after_end_new = set()
        acting = [n for n in acting if guard_ok(st, n, t)]
        for n in acting:
            perform(st, n, t)
        if "hence_same_event" in MUT:
            more = [n for n in st.norms if n.live() and matches(n, ev) and n.a <= t
                    and (n.deadline is None or t <= n.deadline) and not n.probe and n.origin == "HENCE"
                    and n.parent in acting]
            for n in more:
                perform(st, n, t)
    st.after_end_new = set()
    resolve(st, t)
    for u, before_dec in ended_now:
        # the spec does not say what an ending does to the compounds inside the part: where one decides because of what was dropped, flag every later read
        for c in st.comps:
            if c.decided and c.ident not in before_dec and any(n.fate == "dropped" for n in subtree_norms(c)):
                st.flags.add("until-compound-decided-at-ending")


def _snap(st):
    return ({n.ident: (n.fate, n.skipped) for n in st.norms}, {c.ident for c in st.comps if c.decided})


def process(st, ev):
    """One event, with a record of what the events at one stamp changed, so that a read at a later event of the same
    stamp can be told from a read at a later stamp (the oracle reads the log as it stands when the read is reached:
    everything written at earlier events, also at one stamp)."""
    t = ev["t"]
    st.cur_prev = frozenset(st.stampchg.get(t, ()))
    before = _snap(st)
    process_body(st, ev)
    ch = set()
    for n in st.norms:
        if n.ident not in before[0] or before[0][n.ident] != (n.fate, n.skipped):
            ch.add(("n", n.ident))
    for c in st.comps:
        if c.decided and c.ident not in before[1]:
            ch.add(("c", c.ident))
    if ch:
        st.stampchg.setdefault(t, set()).update(ch)
    st.cur_prev = frozenset()



def initial_state(contract, defs=None):
    st = State()
    st.defs = defs or {}
    probe = {"t": "norm", "modal": "MAY", "party": "Obs", "act": "look1", "arg": None, "within": None,
             "hence": {"t": "term", "kind": "FULFILLED"}, "lest": {"t": "term", "kind": "FULFILLED"}, "id": -1}
    top = {"t": "comp", "op": "RAND", "l": contract, "r": probe}
    root = instantiate(st, top, 0, 0, "ROOT", None, (), ())
    for n in st.norms:
        if n.party == "Obs" and n.act == "look1":
            n.probe = True
    st.root = root
    resolve(st, 0)   # a compound decided by literal FULFILLED/BREACH is decided when armed (observed 0)
    return st


# ------------------------------------------------------------------ readers

def modal_match(pm, nm):
    if pm == "MUST":
        if "must_not_do" in MUT:
            return nm == "MUST"
        return nm in ("MUST", "DO")
    return pm == nm


def pat_norms(st, pat):
    out = []
    for n in st.norms:
        if n.probe:
            continue
        if not modal_match(pat["modal"], n.modal):
            continue
        if n.act != pat["action"]:
            continue
        if pat["bearer"] != "_" and "ignore_bearer" not in MUT and pat["bearer"] != n.party:
            continue
        if pat.get("under") and "under_ignored" not in MUT and pat["under"] != n.origin:
            continue
        out.append(n)
    return out


def okb(x, d, P, fl):
    """x was fulfilled as at d, every performance in it by P (N8 and norm-log-read.md)."""
    if isinstance(x, TermI):
        if x.kind != "FULFILLED":
            return False
        if x.via_failure:
            fl.add("lest-fulfilled-literal")
        return True
    if isinstance(x, NormI):
        if x.fate is None or x.fobs > d:
            return False
        if x.fate == "dropped":
            # UNTIL-SPEC §8, "What the norm log says of an ending": a dropped norm gets a fate of its own; "No word of a read sees that state,
            # and it repairs nothing".
            return False
        f = x.fate
        if f in ("performed", "exercised"):
            if "cure_any_party" not in MUT and x.party != P:
                return False
            return okb(x.cont, d, P, fl)
        if f == "lapsed":
            if x.e["lest"]["t"] != "term":
                fl.add("lapsed-may-with-continuation")
            if "lapse_repairs" in MUT:
                return okb(x.cont, d, P, fl)
            return False
        if f == "violated":
            if x.party != P:
                fl.add("violated-shant-other-party-in-cure")
            return okb(x.cont, d, P, fl)
        return okb(x.cont, d, P, fl)   # failed, kept
    if isinstance(x, UntilI):
        fl.add("until-in-cure-chain")          # the spec does not say what a cure is when the remedy is a part with an ending of its own
        ok = okb(x.part, d, P, fl)
        if x.follow is not None:
            ok = ok and okb(x.follow, d, P, fl)
        return ok
    if isinstance(x, BarrierI):
        fl.add("barrier-in-cure-chain")
        if x.joined is not None and x.jobs <= d:
            return okb(x.joined, d, P, fl)
        return False
    if x.op == "RAND":
        a = okb(x.l, d, P, fl)
        b = okb(x.r, d, P, fl)
        return a and b
    sl = status_asof(x.l, d) == "ful"
    sr = status_asof(x.r, d) == "ful"
    if not sl and not sr:
        return False
    if sl and sr:
        a, b = okb(x.l, d, P, fl), okb(x.r, d, P, fl)
        if "ror_left_settles" in MUT:
            return a
        if a == b:
            return a
        # N8: "with two alternatives fulfilled, the earliest by its own norm's instant settled it; if two
        # share an instant and the cure answers differ, or an alternative is itself a compound, the reader
        # refuses by name".  Decided by the spec when both are norms with different instants; the instant
        # axis (effective or observed) is not named, so a disagreement between the two axes is flagged.
        if isinstance(x.l, NormI) and isinstance(x.r, NormI) and (x.l.fobs != x.r.fobs or x.l.feff != x.r.feff):
            by_obs = (x.l.fobs < x.r.fobs) if x.l.fobs != x.r.fobs else None
            by_eff = (x.l.feff < x.r.feff) if x.l.feff != x.r.feff else None
            if by_obs is not None and by_eff is not None and by_obs != by_eff:
                fl.add("ror-both-fulfilled-instant-axis")
            first_left = by_obs if by_obs is not None else by_eff
            return a if first_left else b
        fl.add("ror-both-answers-differ")   # spec: the reader refuses by name
        return a
    if "ror_left_settles" in MUT:
        return okb(x.l, d, P, fl) if sl else okb(x.r, d, P, fl)
    return okb(x.l if sl else x.r, d, P, fl)


def read_norm(st, n, word, d, fl):
    """Does the phrase `word`, asked as at d, hold of norm n?"""
    okey = "feff" if "asof_effective" in MUT else "fobs"
    fo = getattr(n, okey)
    if word == "OUTSTANDING":
        if n.fate == "dropped" and "until_dropped_outstanding" in MUT:
            return True
        oa = n.a if "asof_effective" in MUT else n.oa
        if oa > d:
            return False
        if n.fate is not None and fo is not None and fo <= d:
            return False
        if "ignore_decided" not in MUT:
            for c in n.encl:
                if n.ident in st.lost_late and "ended_choice_hides_nothing" in MUT:
                    continue
                if c.decided and c.dobs <= d:
                    return False
                if c.decided and c.dkind == "breach" and c.dobs > d and ror_anchor_early(c, d):
                    # the join's observed instant: N3 says an ROR takes the maximum of its operands' observed
                    # instants, consequences.md says the breach is anchored at the first-shown decisive failure;
                    # a RAND breached by such an ROR inherits the instant
                    fl.add("ror-join-observed-ambiguous")
        return True
    if word == "PERFORMED":
        return n.fate == "performed" and fo <= d
    if word == "EXERCISED":
        return n.fate == "exercised" and fo <= d
    if word == "LAPSED":
        return n.fate == "lapsed" and fo <= d
    if word == "VIOLATED":
        if "swap_kept_violated" in MUT:
            return n.fate == "kept" and fo <= d
        return n.fate == "violated" and fo <= d
    if word == "KEPT":
        if "swap_kept_violated" in MUT:
            return n.fate == "violated" and fo <= d
        return n.fate == "kept" and fo <= d
    if word in ("EVER FAILED", "UNCURED", "REPAIRED"):
        if not (n.fate == "failed" and fo <= d):
            return False
        if word == "EVER FAILED":
            if "failed_only_with_norm" in MUT:
                return n.cont is not None and not isinstance(n.cont, TermI)
            return True
        f2 = Flags()
        cured = okb(n.cont, d, n.party, f2)
        fl |= f2
        if "repaired_if_armed" in MUT:
            cured = n.cont is not None and not isinstance(n.cont, TermI)
        return cured if word == "REPAIRED" else (not cured)
    raise ValueError(word)


def stamp_dependent(st, pr, prev):
    """Does this read depend on an entry or a decision written by an earlier event of the same stamp?  (matched norms, for
    UNCURED / REPAIRED the norms a failure of a matched norm armed, and the compounds enclosing them)"""
    if not prev:
        return False
    ns = list(pat_norms(st, pr["pat"])); depn = list(ns)
    if pr["word"] in ("UNCURED", "REPAIRED"):
        for n in ns:
            if n.fate == "failed" and n.cont is not None:
                depn += subtree_norms(n.cont)
    for n in depn:
        if ("n", n.ident) in prev:
            return True
        for c in n.encl:
            if ("c", c.ident) in prev:
                return True
    return False


def read(st, pr, now):
    """Answer a probe: returns (value, flags)."""
    if pr["word"] == "NONE":
        return True, Flags()
    pat = pr["pat"]
    d = now if pr["asof"] is None else pr["asof"]
    if "now_off" in MUT and pr["asof"] is None:
        d = now - 0.5
    fl = Flags()
    ns = pat_norms(st, pat)
    if any(n.ident in st.undated_spared | st.undated_beside and n.fobs is not None and d >= n.fobs for n in ns):
        fl.add("expires-ror-undated-with-later-side")
    if any(n.ident in st.let_go for n in ns):
        fl.add("expires-let-go-in-a-lost-rand")
    if any(d >= st.lost_late.get(n.ident, float("inf")) for n in ns):
        fl.add("settled-after-the-ending")
    # the remedy, the failures that it stands after, and what it led to; and, where the read is about none of the shapes above, what l4 answers of the
    # rest of a contract that has lost a remedy
    about = {m.ident for n in ns for m in chain_of(n)}
    if about & st.remedy_1509 or (st.remedy_1509 and not fl):
        fl.add("expires-remedy-in-a-lost-rand")
    if about & st.remedy_1515 or (st.remedy_1515 and not fl):
        fl.add("until-remedy-in-a-failed-choice")
    skipping = "no_skip_dropped" not in MUT
    val = False
    for n in ns:
        if n.skipped is not False and n.skipped is not None and skipping:
            pos = pr["word"] in ("PERFORMED", "EXERCISED", "LAPSED", "KEPT", "VIOLATED")
            after = d >= n.skipped
            if pos:
                # the five words for what was done are not named by N18; only a norm that has such a fate can differ
                if n.fate is not None:
                    fl.add("dropped-alt-positive-fate-after-settle" if after else "dropped-alt-positive-fate-asof-before-settle")
                continue
            # OUTSTANDING / EVER FAILED / UNCURED / REPAIRED: N18, N13, N8 say skip (and the reader refuses)
            # N18: "a read made before it sees them, as it did at the time.  So asking later what a reader saw at an earlier moment still
            # gives the answer it got": an AS OF before the instant the settle was shown reads the dropped norm as it stood.
            if after or "dropped_side_skipped_before_settle" in MUT:
                continue
        if n.tag:
            fl |= set(n.tag)
        if n.barrier is not None and pr["word"] in ("UNCURED", "REPAIRED") and n.fate == "failed":
            fl.add("barrier-member-failed-cure")
        if read_norm(st, n, pr["word"], d, fl):
            val = True
    if st.flags:
        fl |= st.flags
    return val, fl


def unmet_parties(st, pr):
    """Whose norms the read can be about and have not been offered an event: with a record for a party, l4 knows those only
    as they were written (NORM-LOG-SPEC N7, rule 4).  UNCURED and REPAIRED follow a failure to other norms, so they are about any."""
    pat = pr["pat"]
    return {n.party for n in st.norms if not n.probe and not n.met
            and (pr["word"] in ("UNCURED", "REPAIRED") or n.act == pat["action"] and modal_match(pat["modal"], n.modal))}


def simulate(case, unmet=None):
    """Return {read index: (value, flags)} for every read of the case; the value is None for a read as of an instant after the clock.
    `unmet`, a dictionary, is given for each read the parties that `unmet_parties` tells."""
    contract = case["contract"]
    events = case["events"]
    st = initial_state(contract, case.get("defs"))
    out = {}
    by_k = {}
    for i, pr in enumerate(case["probes"]):
        by_k.setdefault((pr["k"], pr["delta"]), []).append((i, pr))
    for k in range(0, len(events) + 1):
        if k > 0:
            process(st, events[k - 1])
        tk = st.t
        for (kk, delta), lst in sorted(by_k.items()):
            if kk != k:
                continue
            s2 = copy.deepcopy(st)
            tp = tk + delta
            if delta:
                process(s2, {"k": "wait", "t": tp})
            for i, pr in lst:
                if unmet is not None:
                    unmet[i] = set() if pr["word"] == "NONE" else unmet_parties(s2, pr)
                if pr["asof"] is not None and pr["asof"] > s2.horizon:
                    out[i] = (None, Flags(["future-asof"]))
                    continue
                v, fl = read(s2, pr, tp)
                if delta == 0 and stamp_dependent(s2, pr, s2.stampchg.get(tp, ())):
                    fl.add("same-stamp-second-event")
                out[i] = (v, fl)
    return out
