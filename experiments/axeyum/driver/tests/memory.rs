//! The program keeps to the memory it is given, and a proof it has found is not lost with the certificate.
use std::fmt::Write as _;
use std::io::Write as _;
use std::process::{Command, Output, Stdio};

fn asked(script: &str, more: &[&str]) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_l4-axeyum"))
        .args(["-", "--timeout-ms", "20000"])
        .args(more)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("the driver starts");
    child.stdin.take().expect("its standard input").write_all(script.as_bytes()).expect("the question is sent");
    child.wait_with_output().expect("its output")
}

/// Ten pigeons, nine holes: more search than one megabyte holds.
fn pigeons() -> String {
    let mut s = String::from("(set-logic QF_UF)\n");
    let each = |i: usize| (0..9).map(|j| format!("p{i}_{j}")).collect::<Vec<_>>();
    for i in 0..10 {
        for p in each(i) {
            let _ = writeln!(s, "(declare-const {p} Bool)");
        }
        let _ = writeln!(s, "(assert (or {}))", each(i).join(" "));
        for k in 0..i {
            for (p, q) in each(i).iter().zip(each(k)) {
                let _ = writeln!(s, "(assert (not (and {p} {q})))");
            }
        }
    }
    s + "(check-sat)\n"
}

#[test]
fn a_question_that_needs_more_ends_as_z3_does() {
    let out = asked(&pigeons(), &["--memory-limit-mb", "1"]);
    assert_eq!(out.status.code(), Some(101), "{out:?}");
    assert_eq!(String::from_utf8_lossy(&out.stderr), "(error \"out of memory\")\n");
    assert!(out.stdout.is_empty(), "{out:?}");
}

/// That no square is negative is proved at once, and making its certificate takes ever more memory
/// (seen at b7cecdf420 on 2026-12-24).
#[test]
fn a_proof_is_not_lost_to_a_large_certificate() {
    let square = "(set-logic ALL)(declare-const x Real)(assert (< (* x x) 0.0))(check-sat)";
    let out = asked(square, &["--memory-limit-mb", "16"]);
    assert_eq!(
        String::from_utf8_lossy(&out.stdout),
        "unsat\n; note: no certificate: making one took more memory than the limit, so this rests on Axeyum's search\n"
    );
    assert!(out.status.success(), "{out:?}");
}

/// A limit that cannot be read is not taken for none.
#[test]
fn a_limit_that_is_no_number_is_refused() {
    let out = Command::new(env!("CARGO_BIN_EXE_l4-axeyum")).args(["-", "--memory-limit-mb", "2GB"]).output().expect("the driver runs");
    assert_eq!(out.status.code(), Some(2), "{out:?}");
    assert!(String::from_utf8_lossy(&out.stderr).contains("--memory-limit-mb takes a whole number, and was given 2GB"), "{out:?}");
}

/// The limit is there when it is asked for, and an answer within it is the answer.
#[test]
fn an_answer_within_the_limit_is_the_answer() {
    let script = "(set-logic QF_LRA)\n(declare-const x Real)\n(assert (> x 1.0))\n(assert (< x 0.0))\n(check-sat)\n";
    let without = asked(script, &[]);
    assert!(String::from_utf8_lossy(&without.stdout).starts_with("unsat\n; note: certificate ("), "{without:?}");
    let within = asked(script, &["--memory-limit-mb", "64"]);
    assert_eq!(within.stdout, without.stdout);
}
