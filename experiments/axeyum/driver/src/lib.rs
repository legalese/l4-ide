//! Ask Axeyum one SMT-LIB script, and say what the answer rests on.
//!
//! The answer is the text z3 or cvc5 would print, so L4 reads it as it reads
//! theirs. After `unsat` come comment lines beginning `; note: `, which L4 shows
//! beside the verdict: whether Axeyum made a certificate, and whether its
//! checker, starting again from the script's own text, accepted it. Both are
//! about the script Axeyum was given, which L4 may have restated.
//!
//! A certificate can take far longer than the proof it is of, and longer than the
//! limit given: that no square is negative was proved at once, and its certificate
//! was not ready after 12 seconds (at b7cecdf420, 2026-12-23). So the two are asked
//! for apart, and a proof whose certificate is not ready in time is given without
//! one. What is said of Axeyum in this file was seen at that commit.

use axeyum_solver::{
    CheckResult, Evidence, SmtLibResponse, SolverConfig, produce_evidence_smtlib_with_script, solve_smtlib_session,
};
use std::fmt::Write as _;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
#[cfg(not(target_arch = "wasm32"))]
use std::{sync::mpsc, thread, time::Instant};

/// The commit this was built from, which `bin/build-axeyum.sh` reads from the checkout.
pub const AXEYUM_REV: &str = match option_env!("AXEYUM_REV") {
    Some(rev) => rev,
    None => "of an unrecorded commit",
};

/// How the note about a certificate the checker turned down begins. L4 looks for these words
/// (`restating` in `jl4-core/src/L4/Prove/Restate.hs`).
pub const REJECTED: &str = "CERTIFICATE REJECTED";

/// Set where Axeyum's checker or its evidence is against an `unsat`, before a word is made of that:
/// making it takes memory, and a program that had none left would give the `unsat` as a proof.
pub static AGAINST: AtomicBool = AtomicBool::new(false);

/// `get-value` gives a name with a space without the bars it was written with, so put them back.
fn quoted(t: &str) -> String {
    let bare = t.contains(|c: char| c.is_whitespace() || c == ';' || c == '"');
    if bare && !t.contains(['(', ')', '|']) { format!("|{t}|") } else { t.to_owned() }
}

/// The note where there is no certificate because it was not ready in time, or making it stopped short.
pub const LATE: &str = "no certificate was ready: this rests on Axeyum's search";

/// The note where there is no certificate because making it took more memory than the limit.
pub const TOO_LARGE: &str = "no certificate: making one took more memory than the limit, so this rests on Axeyum's search";

fn config(timeout: Option<Duration>) -> SolverConfig {
    timeout.map_or_else(SolverConfig::new, |t| SolverConfig::new().with_timeout(t))
}

/// What an `unsat` to this script rests on. `Err` where Axeyum's own checker or
/// evidence is against it, and there is no answer.
///
/// # Errors
/// A rejected certificate.
pub fn certify(script: &str, timeout: Option<Duration>) -> Result<String, String> {
    let report = match produce_evidence_smtlib_with_script(script, &config(timeout)) {
        Ok(r) => r.report,
        Err(e) => return Ok(format!("no certificate ({e}): this rests on Axeyum's search")),
    };
    let accepted = report.evidence.check_smtlib_outcome(script).ok().map(|c| (c.is_verified(), c.is_failed())).unwrap_or((false, false));
    if against(&report.evidence, accepted) {
        AGAINST.store(true, Ordering::SeqCst);
    }
    let said = note(&report.evidence, accepted);
    if said.starts_with(REJECTED) { Err(said) } else { Ok(said) }
}

/// Is the evidence for an `unsat` against it? Asking takes no memory.
fn against(evidence: &Evidence, (_, failed): (bool, bool)) -> bool {
    // the evidence comes from a second run, so it can contradict the answer
    failed || matches!(evidence, Evidence::Sat(_))
}

/// What to say of the evidence for an `unsat`, given whether the checker verified it and whether it turned it down.
fn note(evidence: &Evidence, (verified, failed): (bool, bool)) -> String {
    let kind = evidence.kind_label();
    match evidence {
        Evidence::Sat(_) => format!("{REJECTED} ({kind}): Axeyum answered unsat, and then gave evidence of sat"),
        _ if failed => format!("{REJECTED} ({kind}) by Axeyum's checker"),
        // The checker decides each arithmetic step of this kind again. One over real numbers must
        // come with multipliers that prove it (Farkas), which are checked, as in `UnsatLraDpll`. One
        // over whole numbers is the word of the solver's own search, which gives back no such proof.
        // (`verify` in dpll_lia.rs and dpll_t.rs, `check_with_lra` and `lia_simplex_capped` in lra.rs.)
        Evidence::UnsatArithDpll(_) if verified => {
            format!("certificate ({kind}) accepted by Axeyum's checker, which decides steps over whole numbers by the solver's own search")
        }
        _ if verified => format!("certificate ({kind}) accepted by Axeyum's checker"),
        _ => "no certificate: this rests on Axeyum's search".to_owned(),
    }
}

/// [`solve`], and then for an `unsat` [`certify`], both within the limit. `proved` is told of an
/// `unsat` before its certificate is asked for, which can fail in ways that end the program.
///
/// # Errors
/// As those two.
#[cfg(not(target_arch = "wasm32"))]
pub fn answer(script: &str, timeout: Option<Duration>, proved: impl FnOnce(&str)) -> Result<String, String> {
    let started = Instant::now();
    let said = solve(script, timeout)?;
    if !said.starts_with("unsat") {
        return Ok(said);
    }
    proved(&said);
    let left = timeout.map(|t| t.saturating_sub(started.elapsed()));
    let (send, receive) = mpsc::channel();
    let text = script.to_owned();
    // left running if it is late: the program ends with its answer
    let started = thread::Builder::new().stack_size(256 << 20).spawn(move || send.send(certify(&text, left)));
    let note = match (started, left) {
        (Err(_), _) => Ok(LATE.to_owned()),
        (Ok(_), Some(t)) => receive.recv_timeout(t).unwrap_or_else(|_| Ok(LATE.to_owned())),
        (Ok(_), None) => receive.recv().unwrap_or_else(|_| Ok(LATE.to_owned())),
    };
    Ok(format!("{said}; note: {}\n", note?))
}

/// `Ok` is what a solver prints; `Err` is why there is no answer.
///
/// # Errors
/// An `unknown`, with Axeyum's reason, or a script it cannot take.
pub fn solve(script: &str, timeout: Option<Duration>) -> Result<String, String> {
    let responses = solve_smtlib_session(script, &config(timeout)).map_err(|e| format!("Axeyum stopped: {e}"))?;
    let mut out = String::new();
    for r in &responses {
        match r {
            SmtLibResponse::CheckSat(CheckResult::Sat(_)) => out.push_str("sat\n"),
            SmtLibResponse::CheckSat(CheckResult::Unsat) => {
                out.push_str("unsat\n");
                // the script's get-value has no model to read
                return Ok(out);
            }
            SmtLibResponse::CheckSat(CheckResult::Unknown(why)) => {
                return Err(format!("the solver said unknown: {}: {}", why.kind.wire_name(), why.detail));
            }
            SmtLibResponse::Values(pairs) => {
                let body: Vec<_> = pairs.iter().map(|(t, v)| format!("({} {v})", quoted(t))).collect();
                let _ = writeln!(out, "({})", body.join(" "));
            }
            SmtLibResponse::Unsupported { command, detail } => {
                let _ = writeln!(out, "unsupported ; {command}: {}", detail.replace('\n', " "));
            }
            SmtLibResponse::Error { command, message } => {
                let _ = writeln!(out, "(error \"{command}: {}\")", message.replace('"', "\"\""));
            }
            _ => {}
        }
    }
    Ok(out)
}

#[cfg(target_arch = "wasm32")]
mod wasm {
    use std::time::Duration;
    use wasm_bindgen::prelude::*;

    /// The answer, without what an `unsat` rests on; an exception carries why there is none.
    #[wasm_bindgen]
    pub fn solve(script: &str, ms: u32) -> Result<String, JsValue> {
        super::solve(script, Some(Duration::from_millis(ms.into()))).map_err(|e| JsValue::from_str(&e))
    }

    /// What an `unsat` rests on. It can overrun its limit, and nothing here can stop it, so call it
    /// where it can be stopped. An exception means that Axeyum's own checker is against the answer.
    #[wasm_bindgen]
    pub fn certify(script: &str, ms: u32) -> Result<String, JsValue> {
        super::certify(script, Some(Duration::from_millis(ms.into()))).map_err(|e| JsValue::from_str(&e))
    }

    /// The note where there is no certificate because it was not ready in time, or making it stopped short.
    #[wasm_bindgen]
    #[must_use]
    pub fn late() -> String {
        super::LATE.to_owned()
    }

    #[wasm_bindgen]
    #[must_use]
    pub fn revision() -> String {
        super::AXEYUM_REV.to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn answer(script: &str, timeout: Option<Duration>) -> Result<String, String> {
        super::answer(script, timeout, |_| ())
    }

    const HALF: &str = "(set-logic ALL)(declare-const x Real)(assert (< x 1.0))";

    #[test]
    fn unsat_says_what_it_rests_on_and_ignores_get_value() {
        let out = answer(&format!("{HALF}(assert (> x 1.0))(check-sat)(get-value (x))"), None).unwrap();
        assert!(out.starts_with("unsat\n; note: "), "{out}");
        assert_eq!(out.lines().count(), 2, "{out}");
    }

    #[test]
    fn a_proof_is_not_lost_to_a_slow_certificate() {
        // proved at once, and its certificate was not ready after 12 seconds (b7cecdf420)
        let square = "(set-logic ALL)(declare-const x Real)(assert (< (* x x) 0.0))(check-sat)";
        let started = Instant::now();
        let out = answer(square, Some(Duration::from_secs(2))).unwrap();
        assert!(out.starts_with("unsat\n; note: "), "{out}");
        assert!(started.elapsed() < Duration::from_secs(10), "{:?}", started.elapsed());
    }

    #[test]
    fn a_certificate_over_whole_numbers_says_how_its_steps_are_decided() {
        let two = |sort: &str, three: &str, five: &str| {
            format!(
                "(set-logic ALL)(declare-const x {sort})(declare-const y {sort})(assert (or (< x {three}) (< y {three})))(assert (> x {five}))(assert (> y {five}))(check-sat)"
            )
        };
        let whole = answer(&two("Int", "3", "5"), None).unwrap();
        assert!(whole.contains("(unsat-arith-dpll) accepted by Axeyum's checker, which decides steps over whole numbers"), "{whole}");
        let real = answer(&two("Real", "3.0", "5.0"), None).unwrap();
        assert!(real.ends_with("(unsat-lra-dpll) accepted by Axeyum's checker\n"), "{real}");
    }

    #[test]
    fn a_name_with_a_space_is_quoted() {
        let out = answer("(set-logic ALL)(declare-const |the age| Int)(assert (= |the age| 18))(check-sat)(get-value (|the age|))", None);
        assert_eq!(out.unwrap(), "sat\n((|the age| 18))\n");
    }

    #[test]
    fn a_script_it_cannot_take_is_no_answer() {
        assert!(answer("(set-logic ALL)(assert (foo))(check-sat)", None).is_err());
    }

    #[test]
    fn a_certificate_turned_down_is_rejected_whatever_its_kind() {
        let said = |script: &str| produce_evidence_smtlib_with_script(script, &SolverConfig::new()).unwrap().report.evidence;
        let unsat = said(&format!("{HALF}(assert (> x 1.0))(check-sat)"));
        assert!(note(&unsat, (false, true)).starts_with(REJECTED));
        assert!(note(&unsat, (true, false)).starts_with("certificate ("));
        assert!(note(&unsat, (false, false)).starts_with("no certificate"));
        // evidence of sat, verified or not, contradicts the unsat it was asked about
        let sat = said(&format!("{HALF}(check-sat)"));
        assert!(note(&sat, (true, false)).starts_with(REJECTED));
        // and that is known before the words for it are made
        for evidence in [&unsat, &sat] {
            for seen in [(true, false), (false, true), (false, false)] {
                assert_eq!(against(evidence, seen), note(evidence, seen).starts_with(REJECTED));
            }
        }
    }
}
