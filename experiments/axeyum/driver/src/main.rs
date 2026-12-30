//! `l4-axeyum - [--timeout-ms N] [--memory-limit-mb N]`: a script on standard
//! input, the answer on standard output, the reason for an `unknown` on
//! standard error. Without a flag there is no such limit.
use l4_axeyum::{AGAINST, AXEYUM_REV, REJECTED, TOO_LARGE, answer};
use std::io::Write as _;
use std::process::ExitCode;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

mod memory;

/// Set by the one thread that prints: the answer, or why there is none.
static ANSWERED: AtomicBool = AtomicBool::new(false);

/// What to print of a proof that has been found, while its certificate is being made.
static PROVED: OnceLock<String> = OnceLock::new();

/// Is it for this thread to print? What it does from then on needs no leave of the memory limit:
/// stopped there, it could not say what it has to.
fn speaks() -> bool {
    let first = !ANSWERED.swap(true, Ordering::SeqCst);
    if first {
        memory::unlimited();
    }
    first
}

/// Another thread is printing, and ends the program.
fn wait_for_the_end() -> ! {
    loop {
        thread::sleep(Duration::from_secs(1));
    }
}

/// The program has asked for more memory than it may have. A proof that has been found is given, and
/// only its certificate is lost, as where that is late; not if Axeyum's checker has just turned the
/// certificate down, which is no answer. Otherwise this ends as z3 does at its own limit, with the
/// words and the status that L4 knows from there.
fn out_of_memory() -> ! {
    if !speaks() {
        wait_for_the_end();
    }
    if AGAINST.load(Ordering::SeqCst) {
        let _ = writeln!(std::io::stderr(), "{REJECTED} by Axeyum's checker, with no memory left to say more");
        std::process::exit(3);
    }
    if let Some(proof) = PROVED.get() {
        let _ = write!(std::io::stdout(), "{proof}");
        std::process::exit(0);
    }
    let _ = writeln!(std::io::stderr(), "(error \"out of memory\")");
    std::process::exit(101);
}

/// End this program a twentieth past the limit if nothing has been answered by then. Axeyum's own
/// limit is one it looks at between steps, as its documentation says, so a long step can run past
/// it, and `l4` may no longer be there to end this program (legalese/l4-ide#1275). The twentieth is
/// for what is late but on its way: a proof whose certificate is given up at the limit.
fn hard_stop(limit: Duration) {
    let watch = thread::Builder::new().spawn(move || {
        thread::sleep(limit + limit / 20);
        if speaks() {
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

/// The number after a flag. A limit that cannot be read is not the same as none.
fn number<T: std::str::FromStr>(flag: &str, given: Option<String>) -> T {
    given.as_deref().and_then(|v| v.parse().ok()).unwrap_or_else(|| {
        eprintln!("{flag} takes a whole number, and was given {}", given.as_deref().unwrap_or("nothing"));
        std::process::exit(2);
    })
}

fn main() -> ExitCode {
    let mut timeout = None;
    let mut memory_mb = None;
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--version" => {
                println!("Axeyum {AXEYUM_REV} ({})", std::env::consts::ARCH);
                return ExitCode::SUCCESS;
            }
            "--timeout-ms" => timeout = Some(Duration::from_millis(number(&a, args.next()))),
            // the name it has in Axeyum's `smtcomp_cli`
            "--memory-limit-mb" => memory_mb = Some(number(&a, args.next())),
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
    if let Some(t) = timeout {
        hard_stop(t);
    }
    if let Some(mb) = memory_mb {
        memory::limit(mb);
    }
    let said = answer(&script, timeout, |proof| {
        let _ = PROVED.set(format!("{proof}; note: {TOO_LARGE}\n"));
    });
    if !speaks() {
        wait_for_the_end();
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
