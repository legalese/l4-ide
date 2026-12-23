//! `l4-axeyum - [--timeout-ms N]`: a script on standard input, the answer on
//! standard output, the reason for an `unknown` on standard error.
use l4_axeyum::{AXEYUM_REV, answer};
use std::process::ExitCode;
use std::time::Duration;

fn main() -> ExitCode {
    let mut timeout = None;
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--version" => {
                println!("Axeyum {AXEYUM_REV} ({})", std::env::consts::ARCH);
                return ExitCode::SUCCESS;
            }
            "--timeout-ms" => timeout = args.next().and_then(|v| v.parse().ok()).map(Duration::from_millis),
            "-" => {}
            other => {
                eprintln!("unknown argument {other}");
                return ExitCode::from(2);
            }
        }
    }
    let script = match std::io::read_to_string(std::io::stdin()) {
        Ok(t) => t,
        Err(e) => {
            eprintln!("cannot read standard input: {e}");
            return ExitCode::from(2);
        }
    };
    match answer(&script, timeout) {
        Ok(text) => {
            print!("{text}");
            ExitCode::SUCCESS
        }
        Err(why) => match why.strip_prefix("the solver said unknown: ") {
            Some(reason) => {
                println!("unknown");
                eprintln!("{reason}");
                ExitCode::SUCCESS
            }
            None => {
                eprintln!("{why}");
                ExitCode::from(3)
            }
        },
    }
}
