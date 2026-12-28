"""The oracle's rules made wrong on purpose.

Each entry names one rule of the oracle (a place `"name" in MUT` in sim.py), the section it
comes from, and what the wrong rule says instead.  The fast set (ci.py) makes each rule wrong
in turn and compares with the same answers of l4: a rule whose wrong version no read tells
from the right one is a rule that the test does not hold l4 to.  The ones that cannot be told
apart are listed in known.json, each with the reason.
"""

U = "UNTIL-SPEC "
N = "NORM-LOG-SPEC "

MUTANTS = {
    # ---- UNTIL: an act ends the part
    "until_part_sees_act": (U + "§2 rule 3", "the part sees the act that ends it"),
    "until_act_first": (U + "§2 rule 3", "the part looks at an act before the ending line does"),
    "until_deadline_day_breaches": (U + "§2 rule 5", "a duty due at the instant of the ending act is breached, not dropped"),
    "until_keep_all": (U + "§2 rule 5", "an ending keeps everything that is pending"),
    "until_keep_nothing": (U + "§2 rule 4", "an ending keeps no remedy"),
    "until_no_follow": (U + "§2 rule 6", "nothing follows an ending"),
    "until_no_follow_after_breach": (U + "§2 rule 2, second point", "nothing follows an ending when the part was already breached"),
    "until_repair_revives": (U + "§2 rule 4", "a repair done after the ending leads on to its next step"),
    "until_claim_dropped": (U + "§2 rule 4", "what a claim leads to is dropped with the rest"),
    "until_dropped_outstanding": (U + "§8, what the norm log says of an ending", "a dropped norm still reads OUTSTANDING"),
    "remedy_ending_keeps_follow": (U + "§2 rule 4", "what follows a remedy's own ending runs although the party in breach ended it"),
    "window_ignored": (U + "§1.1 condition 6, §2", "a window on an ending line is not looked at"),
    "act_ignored_with_expires": (U + "§2.1", "an UNTIL line is not looked at when the part also has an EXPIRES line"),
    "ties_last_line": (U + "§2.1", "of two endings on one date, the line written last counts"),
    # ---- EXPIRES: a last day ends the part
    "expires_last_day_exclusive": (U + "§6.1, the whole last day counts", "the last day is over at its first instant"),
    "no_virtual_deadline": (U + "§6.1, the last day is the deadline of whatever has none", "a duty with no date is not breached on the last day"),
    "late_armed_gets_deadline": (U + "§6.1", "a duty with no date that arises only because the last day is over is breached"),
    "expires_over_at_start_ignored": (U + "§6.1", "a part whose last day is over before it begins runs all the same"),
    "expires_ror_undated_breach": (U + "§6.1, last point", "a duty with no date in an ROR is a breach on the last day although another side is open after it"),
    "lost_rand_loses_its_remedy": (U + "§2, rule 4; §6.1", "a remedy that is owed on the last day is dropped, in a RAND, as a side of an ROR with another side left, where another member of the RAND has no date or fails that day"),
    "failed_choice_loses_its_remedy": (U + "§2, rules 2 and 4", "a remedy that is owed when a breached part ends is dropped, in a RAND, as a side of an ROR whose sides failed at one instant"),
    "lost_rand_lets_go_that_day": (U + "§6.1, the table", "a duty due on the last day is let go, and has not failed, in a RAND that is lost that day by a duty with no date, when another side of its ROR was due that day"),
    "expires_no_follow_when_done": (U + "§6.1", "nothing follows the last day when everything in the part was done"),
    "ful_part_ignores_day": (U + "§1.7, §6.1", "a part in which all is done is over before its last day, although something follows that day"),
    "expires_keep_later_duties": (U + "§6.1, the table", "a duty due after the last day is kept"),
    "expires_ban_lapses": (U + "§6.1, the table", "a ban with no date is settled on the last day, instead of ending with the part"),
    "expires_follow_from_event": (U + "§6.1", "what follows runs from the first event after the last day"),
    "expires_follow_requires_open_part": (U + "§6.1", "what follows runs only when the part was still open"),
    "after_from_zero": (U + "§1.3", "EXPIRES AFTER counts from the start of the trace, not of the part"),
    # ---- notices
    "notice_day_exclusive": (U + "§6.3 rule 1", "the day that a notice names is over at its first instant"),
    "notice_ends_now": (U + "§6.3 rule 2", "a notice ends the part at once"),
    "notice_cond_ignored": (U + "§6.3 rule 4", "a notice that does not meet its condition counts"),
    "notice_past_day_counts": (U + "§6.3 rule 4", "a notice that names a day already past counts"),
    "notice_latest_day": (U + "§6.3 rule 5", "of several notices the latest day counts"),
    "notice_later_replaces": (U + "§6.3 rule 5", "a later notice takes the place of an earlier one"),
    "notice_tie_last_given": (U + "§6.3 rule 5", "of two notices for one day on one line, the one given last counts"),
    "notice_tie_by_time": (U + "§2.1, §6.3 rule 5", "of two notices for one day on two lines, the one given first counts, not the line written first"),
    "withdraw_any_time": (U + "§6.3 rules 6 and 7", "a withdrawal has no limit of time"),
    "withdraw_window_exclusive": (U + "§6.3 rule 6", "the last instant of the time allowed for a withdrawal is too late"),
    "withdraw_after_last_day_ok": (U + "§6.3 rule 6", "a notice can be withdrawn after its last day"),
    "withdraw_takes_all": (U + "§6.3 rule 6", "a withdrawal takes back every notice, whatever day it names"),
    "withdraw_without_line": (U + "§6.3 rule 6", "a notice can be withdrawn although the contract does not say so"),
    "notice_when_done_counts": (U + "§6.3 rule 11", "a notice given when everything is done counts"),
    "second_notice_needs_no_follow": (U + "§6.3 rule 11", "a notice given when everything is done counts beside an earlier one that nothing follows"),
    "part_blind_to_notice": (U + "§6.3 rule 10", "the part does not see the notice"),
    # ---- several endings, and an ending inside an ended part
    "last_day_after_act_runs": (U + "§6.3 rule 8", "the last day still comes after an act has ended the part"),
    "inner_end_kills_outer": (U + "§6.3 rule 8", "when a part inside is ended first, the outer last day does not come"),
    "inner_survives_outer": (U + "§6.5", "a part inside goes on to its own last day after the part round it has ended"),
    "ending_drops_beside": (U + "§6.3 rule 9", "an ending drops what stands beside the part"),
    # ---- the order of events
    "deadline_exclusive": ("consequences.md, an event exactly at the deadline is in time", "an act at the deadline is late"),
    "lest_event_clock": ("consequences.md, When the next clock starts", "what a LEST arms counts from the event that showed the miss"),
    "hence_same_event": (N + "§1", "what a HENCE arms is offered the act that armed it"),
    "simultaneous_lapse": (N + "N20", "the deadlines that one event shows lapse together, and the compounds are looked at after all of them"),
    "ror_settle_late": (N + "N20", "a compound is looked at when the event is over, not after each deadline that the event shows"),
    "lost_side_never_dropped": (N + "N20", "the waiting duties of a lost side of an ROR run on"),
    "barrier_join_first": ("EVERY.md, the join line", "what follows ONCE ALL HAVE counts from the first member's act"),
    "barrier_lest_event_clock": ("EVERY.md, the join line", "what a group's LEST arms counts from the event that showed the miss"),
    "barrier_no_letgo": ("EVERY.md", "the members still waiting run on after the group has failed"),
    # ---- the words that read the log
    "ignore_bearer": (N + "N2", "a read does not look at the party it names"),
    "under_ignored": (N + "N2, N8", "a read does not look at UNDER HENCE or UNDER LEST"),
    "must_not_do": (N + "N2; norm-log-read.md, The pattern", "a read that says MUST does not find a DO"),
    "now_off": ("norm-log-read.md, Where a read may be written", "a read without AS OF asks about half a day before its event"),
    "asof_effective": (N + "N3, N13", "AS OF compares the instant a fate took effect, not the one it was shown at"),
    "ignore_decided": (N + "N13", "a duty stays outstanding after the compound it stands in has decided"),
    "swap_kept_violated": ("norm-log-read.md, The nine questions", "KEPT and VIOLATED change places"),
    "failed_only_with_norm": ("norm-log-read.md, The nine questions", "a failure that led straight to a breach is not a failure"),
    "repaired_if_armed": (N + "N8", "a failure is repaired as soon as its remedy is armed"),
    "cure_any_party": (N + "N8", "a failure is repaired whoever performs the remedy"),
    "lapse_repairs": (N + "§6.5, condition 1 of the ruling on UNCURED and REPAIRED", "a permission that merely lapsed repairs a failure"),
    "ror_left_settles": (N + "N8", "of two fulfilled alternatives of a remedy, the one written first settles the cure"),
    "ended_choice_hides_nothing": (N + "N18", "an ROR that is settled after its part has ended hides nothing of the side that lost, where something follows the ending or that side had failed for good"),
    "no_skip_dropped": (N + "N18", "the dropped side of a settled ROR is still read"),
    "dropped_side_skipped_before_settle": (N + "N18", "the dropped side is left out also as of an instant before the choice was settled"),
}
