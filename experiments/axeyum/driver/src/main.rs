//! `l4-axeyum - [--timeout-ms N]`: a script on standard input, the answer on
//! standard output, the reason for an `unknown` on standard error.
use l4_axeyum::{AXEYUM_REV, answer};
use std::io::Write as _;
use std::process::ExitCode;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

/// End this program a twentieth past the limit if nothing has been answered by then. Axeyum's own
/// limit is one it looks at between steps, as its documentation says, so a long step can run past
/// it, and `l4` may no longer be there to end this program (legalese/l4-ide#1275). The twentieth is
/// for what is late but on its way: a proof whose certificate is given up at the limit.
/// Whichever of the two threads sets `answered` first is the one that prints.
fn hard_stop(limit: Duration, answered: Arc<AtomicBool>) {
    let watch = thread::Builder::new().spawn(move || {
        thread::sleep(limit + limit / 20);
        if !answered.swap(true, Ordering::SeqCst) {
            // Not `println!`: where `l4` was killed nobody reads this, and that would end the thread
            // and leave the solver at work, which is the case this is for.
            let _ = writeln!(std::io::stdout(), "unknown");
            let _ = writeln!(std::io::stderr(), "timeout: Axeyum was still at work past its limit, and was stopped");
            std::process::exit(0);
        }
    });
    if let Err(e) = watch {
        eprintln!("no thread to keep the time limit: {e}");
        std::process::exit(2);
    }
}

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
    // from here, as `answer` counts its time, and not from before the script was read
    let answered = Arc::new(AtomicBool::new(false));
    if let Some(t) = timeout {
        hard_stop(t, Arc::clone(&answered));
    }
    let said = answer(&script, timeout);
    if answered.swap(true, Ordering::SeqCst) {
        // the hard stop is printing, and ends the program
        loop {
            thread::park();
        }
    }
    match said {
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
