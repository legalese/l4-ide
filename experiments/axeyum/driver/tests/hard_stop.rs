//! The program ends by its limit whatever the solver does (legalese/l4-ide#1275).
use std::fmt::Write as _;
use std::io::Write as _;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

/// A choice between two records, each of whose arms holds the choice before it: 40 short lines that
/// come to 2^40 leaves when they are counted out. Axeyum (at b7cecdf420) counts them in one step,
/// and its limit is looked at between steps, as its documentation says.
fn choices_in_choices() -> String {
    let mut s = String::from("(set-logic ALL)\n(declare-datatypes ((R 0)) (((mk (f Real)))))\n(declare-const x R)\n(declare-const y R)\n");
    let mut last = "x".to_owned();
    for i in 0..40 {
        let _ = write!(s, "(declare-const c{i} Bool)\n(declare-const d{i} Bool)\n(define-fun r{i} () R (ite c{i} {last} (ite d{i} {last} y)))\n");
        last = format!("r{i}");
    }
    let _ = writeln!(s, "(assert (< (f {last}) 0.0))\n(check-sat)");
    s
}

/// The program at work on that question with a limit of one second.
fn at_work() -> Child {
    let mut child = Command::new(env!("CARGO_BIN_EXE_l4-axeyum"))
        .args(["-", "--timeout-ms", "1000"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("the driver starts");
    child.stdin.take().expect("its standard input").write_all(choices_in_choices().as_bytes()).expect("the question is sent");
    child
}

fn ends_soon(child: &mut Child) {
    let started = Instant::now();
    while child.try_wait().expect("its status").is_none() {
        if started.elapsed() > Duration::from_secs(20) {
            child.kill().expect("it is stopped");
            panic!("still running 20 s after a limit of 1 s");
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn the_program_ends_by_its_limit_though_the_solver_does_not() {
    let mut child = at_work();
    ends_soon(&mut child);
    let out = child.wait_with_output().expect("its output");
    assert_eq!(String::from_utf8_lossy(&out.stdout), "unknown\n");
    assert!(String::from_utf8_lossy(&out.stderr).contains("past its limit, and was stopped"), "{out:?}");
    assert!(out.status.success(), "{out:?}");
}

/// As where `l4` has been killed: there is nobody to print to.
#[test]
fn it_ends_though_nobody_reads_what_it_prints() {
    let mut child = at_work();
    drop(child.stdout.take());
    drop(child.stderr.take());
    ends_soon(&mut child);
}

/// The thread that keeps the limit must not speak over an answer.
#[test]
fn an_answer_in_time_is_the_answer() {
    let mut child = Command::new(env!("CARGO_BIN_EXE_l4-axeyum"))
        .args(["-", "--timeout-ms", "5000"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .expect("the driver starts");
    let script = "(set-logic QF_LRA)\n(declare-const x Real)\n(assert (> x 1.0))\n(assert (< x 0.0))\n(check-sat)\n";
    child.stdin.take().expect("its standard input").write_all(script.as_bytes()).expect("the question is sent");
    let out = child.wait_with_output().expect("its output");
    assert!(String::from_utf8_lossy(&out.stdout).starts_with("unsat\n"), "{out:?}");
}
