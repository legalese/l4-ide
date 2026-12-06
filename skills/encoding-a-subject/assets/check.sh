#!/usr/bin/env bash
# Run every .l4 module in an encoding and print, per module, the numbers that matter:
# error diagnostics, assertions satisfied, assertions failed, assertions refused.
#
# Why not trust the exit code: `l4 run` exits 0 when an #ASSERT refuses, an l4
# built before legalese/l4-ide#518 exits 0 when one fails too, and no exit code
# says which assertion failed or how many ran. An encoding that "ran green" by
# exit code can be carrying any of those.
#
# Why read the line AFTER "Message:": l4 prints some outcomes on the Message line
# itself ("Message:  assertion failed") and others on the next one:
#   * `#ASSERT REFUSED e` where e produces a value: "assertion failed: expected a
#     refusal, but the expression produced a value" (Error severity);
#   * `#ASSERT e` where e REFUSES: "assertion refused: ..." (Warning severity, so it
#     never shows up as an error at all).
# A script that greps the Message line alone undercounts the first and never sees the
# second; a refusing assertion then looks green.
#
# The target check. An encoding is written for a TARGET compiler, `main` or `unstable`, and the
# target comes from the brief, not from the binary you happen to run. `main` rejects, or reads
# differently, much of what `unstable` accepts (references/dialects.md in the writing-l4-rules
# skill), and the only mechanical way to know is to run a main build over the module too. With the
# target `main` (the default) this script runs every module with BOTH binaries and compares the four
# counts. A module whose counts differ, or that errors on main, is red, its line says "reads
# differently on main", and the next line shows the first error main gives.
#
# WHAT IT DOES NOT SEE. It counts error diagnostics and assertion lines, and nothing else. So it
# catches a module main rejects, and a difference that changes an #ASSERT's outcome. It does NOT
# see a different #TRACE outcome: a trace prints FULFILLED or BREACH or a residual obligation, never
# an assertion line, so no count moves. Several differences between main and unstable live there
# (dialects.md marks them "degrades": an input named in a MUST action matches any payload on main,
# a MAY with a LEST lapses to BREACH on unstable and to FULFILLED on main). A trace is compared by
# running it with both builds and reading the two outcomes; this script will not tell you.
#
# TWO RUNS, THE SAME ENVIRONMENT. With the target main every module is run twice with `l4 run`,
# once with your l4 and once with the main build (in the module's directory), and both get your
# environment except that the main run has JL4_LIBRARY_PATH unset. A module that FETCHes or POSTs
# over the network, or reads ENV, does that twice, once with main. For such a module use
# L4_TARGET=unstable and compare by hand, or keep it out of the directory you check against main.
# The comparison is of COUNTS: equal counts can hide a different assertion failing on each side.
# A `NOTE:` line (an assertion that took a TYPICALLY default) also moves the message
# below `Message:`; l4-cli-test runs this script on a module with both layouts.
#
# Usage:  check.sh [DIR]          (DIR defaults to the directory this script is in)
# Env:    L4         the l4 binary you write with        (default: `l4` on PATH)
#         L4_TARGET  main | unstable                    (default: main)
#                    `unstable` skips the main check and says so on stderr; stdout and the exit
#                    status are then what this script printed before the target check existed.
#         L4_MAIN    the path of a main-build l4         (default: whatever fetch-main-l4.sh,
#                    next to this script, prints: the newest main build, cached)
#         L4_FETCH   a fetch-main-l4.sh somewhere else   (default: next to this script)
#         L4_MAIN_BUILD  a main build number for fetch-main-l4.sh to fetch instead of the newest
#                    (ignored, with a line on stderr, when L4_MAIN is set: it is read only when L4_MAIN is not)
#         L4_MAIN_TIMEOUT  seconds each module may take on the main build (default: 300; 0 = no limit).
#                    A module that main cannot finish in that time is red: main is the compiler
#                    that has to read it. Your own l4 is never timed.
#         L4_PROVE_ARGS  extra arguments for `l4 prove`, split on spaces, for a claims module (below):
#                    `--timeout 60` raises the 10 s a solver gets per claim, `--solver z3` asks one
#                    solver only. Default: none, so the solver choice is l4 prove's own. An argument
#                    l4 prove does not know makes the row red, with l4 prove's own message under it.
#
# CLAIMS MODULES (step 6a of the encoding-a-subject skill). A module whose name ends in
# `-properties.l4` holds claims about every input: #ASSERTs that read a section GIVEN. Neither
# run below can read it. `l4 run` cannot decide such an assertion and prints "assertion could not
# be evaluated" at Error severity, which this script would count as a failed assertion; and a
# main build rejects a section GIVEN and has no `prove` command (main builds 98 and 112 list none
# and `l4 prove` exits 1 on them, measured 2026-12-02; build 110 was not run). So such a
# module is NOT run with `l4 run` and NOT run on main. It is checked with `l4 prove`, which needs
# z3 (on PATH, or Z3_EXE), and your l4 must be an unstable build. Its row says how many claims
# were proved, refuted, and unknown. Red means: l4 prove could not run (no z3, a main build, the file
# does not check, an encoding defect, an argument in L4_PROVE_ARGS it does not know); or its coverage
# line or `not attempted:` line could not be read; or the module holds anything but claims; or it sent
# nothing to the solver; or refuted + unknown differs from expected_open, in either direction (zero
# unless you list the module: a claim recorded as a finding, or an `unknown` you have written up in
# NOTES.md, stays in the module and is counted there).
# LOUD AND SILENT. Every red above prints a cause. The failures that used to print nothing were: a
# concrete #ASSERT, an #ASSERT REFUSED, or an #EVAL that errors, in a claims module, because `l4 prove`
# takes only #ASSERTs and prints no other directive's diagnostics unless the file fails to check (an
# `#EVAL 1 DIVIDED BY 0` in a claims module was green, measured 2026-12-02). Those three are now red.
# THE CLAIMS-ONLY RULE, THE RESERVED `-properties.l4` SUFFIX, AND MAKING AN UNREADABLE COVERAGE LINE RED
# ARE CHOICES, NOT RULINGS (decided by Claude 2026-12-02, pending Meng's review).
# "Holds anything but claims" is checked by counting. check.sh counts the module's directive tokens,
# #EVALTRACE, #EVAL, #CHECK, #TRACE and #ASSERT (the five the lexer has, in `directives` in
# jl4-core/src/L4/Lexer.hs), after removing each `--` comment tail, and the row is red unless that
# equals the `N #ASSERT:` of l4 prove's coverage line. That N leaves the #ASSERT REFUSED ones out
# (measured), and the `not attempted:` line's count of them has made the row red before the two are
# compared, so in the comparison the token count is set against N alone. The row then names the
# cause where it can: a concrete #ASSERT, which `l4 prove` decides by evaluation and does not prove (its
# coverage line says "N decided by evaluation"; a false one makes it exit 2 and a refusing one exit 0), or
# an #ASSERT REFUSED, which it never attempts (its `not attempted:` line says "N #ASSERT REFUSED"), or
# any other directive. Such a directive belongs in a tests module, which `l4 run` runs and this script
# counts. A module of that kind that is not a claims module at all must not carry the reserved suffix.
# LIMITS OF THE COUNT. A directive token inside a block comment (`{-` or `/*`), a `//` comment, a string or
# a backtick name is counted though it is not a directive: a false RED, loud, and the message says so.
# `//` comments are not stripped (they are comments, Lexer.hs:853), because `//` also appears in URLs
# inside strings. A `--` that is not a comment (inside a block comment, a string, a backtick name, an
# inline `<<...>>` or a `[...]`) cuts its line short for the stripping, so a directive after it on the line
# is not counted. Where the hidden one is an #ASSERT, the token count falls below l4 prove's N and the
# row says the count could not be made. Where it is an #EVAL, #EVALTRACE, #TRACE or #CHECK, nothing in
# the counts moves, because l4 prove's N counts only #ASSERTs; so a separate grep looks for the shape
# (a `--`, then a quote, a backtick, `-}`, `>>` or `]`, then a `;` and a directive, on one line), and one
# match makes the row red with its own message. That grep also matches some real comments, which is a
# false RED, loud: it flags 5 of the 2023 tracked .l4 files of this repository (measured 2026-12-02), and
# in all 5 the line is a comment.
# WHAT IS SHOWN AND WHAT IS ONLY ARGUED. Run on 2026-12-02: a hidden `; #EVAL` behind a `--` in a block
# comment, a string, a backtick name or an inline `<<...>>` is red (a `[...]` one too, but there it is the
# `;` that does not parse); a directive in the middle of a line with no `;` before it is a parse error,
# which l4 prove reports as a file that does not check (red, with the error). Argued from the lexer source, not proven: that `;` (TSemicolon) is the only
# token that lets a second directive follow on a line, so that a hidden directive needs one and the grep
# sees every shape. Anything beyond that is a residual: not shown, and not chased.
# expected_open is ONE COUNT per module, not a list of claims: it says how many claims may stay
# unproved, and cannot say which. A listed finding that is fixed while a different claim breaks leaves
# the count unchanged and the row green; read the lines under the row against NOTES.md.
# AN `unknown` IS NEVER A PASS, AND A COUNT OF THEM IS NOT PORTABLE. A verdict can depend on machine
# speed (each claim gets `--timeout` seconds, default 10, and past it that solver has no answer) and
# on whether cvc5 is installed (it is asked where z3 gives no answer), so the same module can show a
# different number of `unknown` on two machines, and an expected_open written on one can be red on the
# other. The solver's version is printed under the row, and the L4_PROVE_ARGS in force when there are some.
#
# Exit status: 0 only when no module has an error other than its expected failed
# assertions, no assertion refused, each module fails exactly as often as
# expected_failed says, (target main) every module reads the same on main, and every
# claims module is green as described above.
# 2 when a step could not be run: no l4, a bad L4_TARGET, or target main and no main binary, or an
# expected_open that is not a whole number.
# A run with a step missing is not a full check, so it does not return 0 or 1.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR="${1:-$HERE}"
L4="${L4:-l4}"
TARGET="${L4_TARGET:-main}"
MAIN_TIMEOUT="${L4_MAIN_TIMEOUT:-300}"
PROVE_ARGS="${L4_PROVE_ARGS:-}"
case "$PROVE_ARGS" in *[![:space:]]*) ;; *) PROVE_ARGS="" ;; esac   # only blanks: no arguments

# The first error in a run's output, on one line: its kind (parse or type), where, and what it says.
# The same extraction as etc/dialect-census.sh.
first_error() {
  awk '
    /^File:/ { if (found) exit; src = ""; rng = "" }
    /^  Range:/ { rng = $2 }
    /^  Source:/ { src = $2 }
    /^  Severity: DiagnosticSeverity_Error/ { found = 1; next }
    found && /^  Message:/ { inmsg = 1; next }
    found && inmsg {
      line = $0
      if (line ~ /^ *[0-9]* *\|/) next
      if (line ~ /^ *$/) next
      sub(/^ +/, "", line); sub(/ +$/, "", line)
      text = text (taken ? " " : "") line; taken++
      if (taken >= ((src == "parser" || src == "lexer" || src ~ /^file:/) ? 1 : 3)) exit
    }
    END { if (found) printf "%s %s: %s\n", (src == "parser" || src == "lexer") ? "parse" : ((src == "check") ? "type" : ((src ~ /^file:/) ? "import" : src)), rng, substr(text, 1, 150) }
  '
}

# The line that says why `l4 prove` gave no verdict: the first error when the file does not check, else
# the first `l4 prove:` line that is not the header (no solver; a bad argument), else the coverage
# line (so that a reworded one is on the screen), else the first line that is not Info, blank or the header.
prove_says() { # prove_says OUTPUT FILE
  local o="$1" f="$2" s
  s="$(printf '%s\n' "$o" | first_error)"
  [ -n "$s" ] || s="$(printf '%s\n' "$o" | grep -a -E '^l4 prove: ' | grep -a -v -F -x "l4 prove: $f" | head -n 1)"
  [ -n "$s" ] || s="$(printf '%s\n' "$o" | grep -a -E '^coverage: ' | head -n 1)"
  [ -n "$s" ] || s="$(printf '%s\n' "$o" | grep -a -v -E '^(Info|[[:space:]]*$)' | grep -a -v -F -x "l4 prove: $f" | head -n 1)"
  printf '%s\n' "${s:-(l4 prove printed nothing but its header)}" | cut -c1-200
}

# The main run is a child (and, for a wrapper-style binary, a tree of them) plus a watchdog that
# sleeps for L4_MAIN_TIMEOUT. However this script ends, including by SIGINT, SIGTERM or SIGHUP,
# what it started is killed and its temporary file removed.
kill_tree() { # kill_tree PID: PID and everything it started, children first, quietly
  local c
  if command -v pgrep >/dev/null 2>&1; then
    for c in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$c"; done
  fi
  kill -9 "$1" 2>/dev/null
}
mpid="" wd="" mtmp=""
cleanup() {
  if [ -n "$wd" ]; then kill_tree "$wd"; wd=""; fi
  if [ -n "$mpid" ]; then kill_tree "$mpid"; mpid=""; fi
  if [ -n "$mtmp" ]; then rm -f -- "$mtmp" "$mtmp.timeout"; mtmp=""; fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

# A module that is MEANT to fail (a draft's test cases run against the text as made,
# say) is listed here with its exact count, and named in encoding.json `expected_red`.
# Every real `l4 run` prints "Checking succeeded." or, when it has anything to say, a block that
# starts with "File:" or "Evaluation[". Output with none of them did not come from an l4 that ran
# the module (a stub, `true`, a crash), and a count of zero from it is not a reading of the module.
produced_output() {
  printf '%s\n' "$1" | grep -a -q -E '^(Checking succeeded|File:|Evaluation\[)'
}

expected_failed() {
  case "$1" in
    # tests-red.l4) echo 3 ;;
    *) echo 0 ;;
  esac
}

# A claims module (`*-properties.l4`) that is MEANT to keep claims the solver does not prove:
# one refuted, recorded as a finding, or one `unknown` written up in NOTES.md. List it with the
# exact number of refuted plus unknown claims it keeps; say which and why in NOTES.md.
expected_open() {
  case "$1" in
    # allowance-properties.l4) echo 1 ;;
    *) echo 0 ;;
  esac
}

if ! command -v "$L4" >/dev/null 2>&1; then
  echo "check.sh: no l4 binary at '$L4'. Set L4=/path/to/l4 or put l4 on PATH." >&2
  exit 2
fi

# --- the main binary, when the target is main --------------------------------------------------
MAIN="" MAIN_VERSION=""
case "$TARGET" in
  unstable) echo "check.sh: the target is unstable, so the main check was skipped." >&2 ;;
  main)
    case "$MAIN_TIMEOUT" in
      ""|*[!0-9]*) echo "check.sh: L4_MAIN_TIMEOUT must be a number of seconds, not '$MAIN_TIMEOUT'." >&2; exit 2 ;;
    esac
    MAIN="${L4_MAIN:-}"
    if [ -n "$MAIN" ] && [ -n "${L4_MAIN_BUILD:-}" ]; then
      echo "check.sh: L4_MAIN_BUILD=$L4_MAIN_BUILD is ignored, because L4_MAIN is set; comparing with L4_MAIN=$MAIN." >&2
    fi
    if [ -z "$MAIN" ]; then
      fetch="${L4_FETCH:-$HERE/fetch-main-l4.sh}"
      [ -x "$fetch" ] || fetch="$(command -v fetch-main-l4.sh 2>/dev/null || true)"
      if [ -z "$fetch" ] || [ ! -x "$fetch" ]; then
        echo "check.sh: the target is main, and there is no main-build l4 to compare with: L4_MAIN is not set and fetch-main-l4.sh was not found next to this script." >&2
        echo "          Copy fetch-main-l4.sh from the encoding-a-subject skill's assets/ beside check.sh, or set L4_MAIN=/path/to/a/main/l4." >&2
        echo "          A run with this step missing is not a full check; if the brief says the target is unstable, set L4_TARGET=unstable." >&2
        exit 2
      fi
      MAIN="$("$fetch" ${L4_MAIN_BUILD:+"$L4_MAIN_BUILD"})" || {
        echo "check.sh: the target is main, and fetch-main-l4.sh could not get a main-build l4 (its message is above)." >&2
        echo "          A run with this step missing is not a full check. Set L4_MAIN=/path/to/a/main/l4 to supply one;" >&2
        echo "          if the brief says the target is unstable, set L4_TARGET=unstable." >&2
        exit 2
      }
    fi
    resolved="$(command -v "$MAIN" 2>/dev/null)" || resolved=""
    if [ -z "$resolved" ] || [ ! -x "$resolved" ]; then
      echo "check.sh: the target is main, and '$MAIN' is not an executable l4. A run with this step missing is not a full check." >&2
      exit 2
    fi
    # The main run happens in the module's directory, so a relative path to the binary must be made absolute now.
    case "$resolved" in
      /*) MAIN="$resolved" ;;
      *) MAIN="$(cd "$(dirname "$resolved")" && pwd)/$(basename "$resolved")" ;;
    esac
    MAIN_VERSION="$(env -u JL4_LIBRARY_PATH "$MAIN" --version 2>/dev/null | tr -d '\000' | head -n 1)"
    case "$MAIN_VERSION" in
      unstable-*)
        echo "check.sh: L4_MAIN is an unstable build ($MAIN_VERSION), not a main build. The target is main, so there is nothing to compare." >&2
        exit 2 ;;
      [0-9]*"(main,"*) ;;
      *) echo "check.sh: warning: cannot confirm that $MAIN is a main build (its --version says '${MAIN_VERSION:-nothing}')." >&2 ;;
    esac
    ;;
  *)
    echo "check.sh: L4_TARGET must be main or unstable, not '$TARGET'." >&2
    exit 2 ;;
esac

status=0 total_err=0 total_ok=0 total_bad=0 total_ref=0 n=0
m_err=0 m_ok=0 m_bad=0 m_ref=0 differ=0
if [ "$TARGET" = main ]; then
  echo "target: main. Each module is run with your l4 and with the main build below; the main columns must match."
  echo "main build: ${MAIN_VERSION:-unversioned}"
  printf '%-40s %7s %9s %7s %8s %9s | %6s %9s %7s %8s  %s\n' module errors satisfied failed refused expected "errors" satisfied failed refused "main"
else
  printf '%-40s %7s %9s %7s %8s %9s\n' module errors satisfied failed refused expected
fi
for f in "$DIR"/*.l4; do
  [ -e "$f" ] || { echo "check.sh: no .l4 files in $DIR" >&2; exit 2; }
  m="$(basename "$f")"
  case "$m" in *-properties.l4) continue ;; esac   # a claims module: checked with l4 prove, below
  out="$("$L4" run "$f" 2>&1)"; rc=$?
  msgs="$(printf '%s\n' "$out" | grep -A1 -E '^[[:space:]]*Message:')"
  err=$(printf '%s\n' "$out" | grep -c 'DiagnosticSeverity_Error')
  ok=$(printf '%s\n' "$msgs" | grep -cE 'assertion satisfied')
  bad=$(printf '%s\n' "$msgs" | grep -cE 'assertion failed|assertion could not be evaluated')
  ref=$(printf '%s\n' "$msgs" | grep -cE 'assertion refused')
  exp=$(expected_failed "$m")
  if [ "$TARGET" = main ] && ! produced_output "$out"; then
    echo "check.sh: your l4 ('$L4') printed nothing it recognises for $m, so the target check cannot compare anything. A run with this step missing is not a full check." >&2
    exit 2
  fi
  [ $((err - bad)) -eq 0 ] && [ "$ref" -eq 0 ] && [ "$bad" -eq "$exp" ] || status=1
  total_err=$((total_err + err)) total_ok=$((total_ok + ok)) total_bad=$((total_bad + bad)) total_ref=$((total_ref + ref)) n=$((n + 1))
  if [ "$TARGET" = main ]; then
    # The same module, the same counting, with the main build. JL4_LIBRARY_PATH is unset for it: a
    # library path newer than the binary breaks it with errors that look like the module's.
    # It is bounded by L4_MAIN_TIMEOUT: a module main cannot finish is not readable by main.
    mtmp="$(mktemp "${TMPDIR:-/tmp}/check-main.XXXXXX")" || { echo "check.sh: cannot make a temporary file." >&2; exit 2; }
    ( cd "$DIR" && exec env -u JL4_LIBRARY_PATH "$MAIN" run "$m" >"$mtmp" 2>&1 ) &
    mpid=$!
    wd=""
    if [ "$MAIN_TIMEOUT" -gt 0 ]; then
      ( sleep "$MAIN_TIMEOUT"; kill_tree "$mpid" && touch "$mtmp.timeout" ) >/dev/null 2>&1 &
      wd=$!
    fi
    wait "$mpid" 2>/dev/null; mrc=$?
    mpid=""
    if [ -n "$wd" ]; then kill_tree "$wd"; wait "$wd" 2>/dev/null; wd=""; fi
    timedout=0; [ -e "$mtmp.timeout" ] && timedout=1
    mout="$(tr -d '\000' <"$mtmp")"
    rm -f -- "$mtmp" "$mtmp.timeout"; mtmp=""
    if [ "$timedout" = 0 ] && ! produced_output "$mout"; then
      echo "check.sh: the main build ('$MAIN') printed nothing it recognises for $m (it exited $mrc), so the main step could not run. A run with this step missing is not a full check." >&2
      exit 2
    fi
    mmsgs="$(printf '%s\n' "$mout" | grep -a -A1 -E '^[[:space:]]*Message:')"
    merr=$(printf '%s\n' "$mout" | grep -a -c 'DiagnosticSeverity_Error')
    mok=$(printf '%s\n' "$mmsgs" | grep -a -cE 'assertion satisfied')
    mbad=$(printf '%s\n' "$mmsgs" | grep -a -cE 'assertion failed|assertion could not be evaluated')
    mref=$(printf '%s\n' "$mmsgs" | grep -a -cE 'assertion refused')
    verdict="same"
    if [ "$timedout" = 1 ]; then
      verdict="reads differently on main (it did not finish in $MAIN_TIMEOUT s)"
    elif [ "$merr" -ne "$err" ] || [ "$mok" -ne "$ok" ] || [ "$mbad" -ne "$bad" ] || [ "$mref" -ne "$ref" ]; then
      verdict="reads differently on main"
    elif [ "$mrc" != 0 ] && [ "$merr" -eq 0 ] && [ "$rc" = 0 ]; then
      verdict="reads differently on main (it exited $mrc and printed no error)"
    fi
    [ "$verdict" = same ] || { status=1; differ=$((differ + 1)); }
    printf '%-40s %7d %9d %7d %8d %9d | %6d %9d %7d %8d  %s\n' "$m" "$err" "$ok" "$bad" "$ref" "$exp" "$merr" "$mok" "$mbad" "$mref" "$verdict"
    if [ "$verdict" != same ] && [ "$merr" -gt 0 ]; then
      printf '    main says: %s\n' "$(printf '%s\n' "$mout" | first_error)"
    fi
    m_err=$((m_err + merr)) m_ok=$((m_ok + mok)) m_bad=$((m_bad + mbad)) m_ref=$((m_ref + mref))
  else
    printf '%-40s %7d %9d %7d %8d %9d\n' "$m" "$err" "$ok" "$bad" "$ref" "$exp"
  fi
done
if [ "$TARGET" = main ]; then
  printf '%-40s %7d %9d %7d %8d %9s | %6d %9d %7d %8d\n' "TOTAL ($n modules)" "$total_err" "$total_ok" "$total_bad" "$total_ref" "" "$m_err" "$m_ok" "$m_bad" "$m_ref"
else
  printf '%-40s %7d %9d %7d %8d\n' "TOTAL ($n modules)" "$total_err" "$total_ok" "$total_bad" "$total_ref"
fi
echo "(a failed assertion is also an error; any other error, or any refused assertion, makes the run red)"

# --- claims modules: l4 prove, with your l4 only -----------------------------------------------
whole_number() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
claims_n=0
for f in "$DIR"/*-properties.l4; do
  [ -e "$f" ] || continue
  m="$(basename "$f")"
  cexp=$(expected_open "$m")
  # A count that is not a whole number would make the comparison below error, and an error reads as
  # "not different": the row would be green. So it stops the run instead, before the header is printed.
  # Exit 2 rather than 1, as for any step that could not be run (decided by Claude 2026-12-02, pending Meng's review).
  if ! whole_number "$cexp"; then
    echo "check.sh: expected_open for $m must be a whole number, not '$cexp'" >&2
    exit 2
  fi
  if [ "$claims_n" -eq 0 ]; then
    echo
    printf '%-40s %7s %8s %8s %9s\n' "claims, checked with l4 prove" proved refuted unknown expected
  fi
  claims_n=$((claims_n + 1))
  # L4_PROVE_ARGS is split on spaces on purpose, and not glob-expanded (set -f); an array would fail
  # under `set -u` in bash 3.2.
  set -f
  # shellcheck disable=SC2086
  pout="$("$L4" prove $PROVE_ARGS "$f" 2>&1)"; prc=$?
  set +f
  cov="$(printf '%s\n' "$pout" | grep -a -E '^coverage: .*obligations?: [0-9]+ proved, [0-9]+ refuted, [0-9]+ unknown' | head -n 1)"
  if [ -z "$cov" ] || { [ "$prc" -ne 0 ] && [ "$prc" -ne 2 ] && [ "$prc" -ne 3 ]; }; then
    # l4 prove did not run to a verdict: exit 1 (no solver, the file does not check, a main build
    # with no prove command, an argument it does not know) or 4 (an encoding defect), or output
    # whose coverage line cannot be read.
    if [ "$prc" -eq 4 ]; then
      why="l4 prove exited 4: an ENCODING DEFECT, a bug in l4 prove and not a fact about your rules"
    elif [ "$prc" -eq 0 ] || [ "$prc" -eq 2 ] || [ "$prc" -eq 3 ]; then
      why="could not read the coverage line (l4 prove exited $prc)"
    else
      why="l4 prove exited $prc"
    fi
    printf '%-40s %7s %8s %8s %9d   RED: %s\n' "$m" "?" "?" "?" "$cexp" "$why"
    if [ "$prc" -eq 4 ]; then
      printf '%s\n' "$pout" | grep -a -A1 -E '^  ENCODING DEFECT' | grep -a -v '^--' | cut -c1-200 | sed 's/^/    /'
    else
      if [ "$prc" -eq 1 ]; then lead="l4 prove says"; else lead="l4 prove printed, after its header"; fi
      printf '    %s: %s\n' "$lead" "$(prove_says "$pout" "$f")"
      if [ "$prc" -eq 1 ]; then
        printf '    (l4 prove needs an unstable l4 and z3: `%s prove --help`, and `%s --version` says which build this is)\n' "$L4" "$L4"
      fi
    fi
    [ -z "$PROVE_ARGS" ] || printf '    l4 prove arguments (L4_PROVE_ARGS): %s\n' "$PROVE_ARGS"
    status=1
    continue
  fi
  cp=$(printf '%s\n' "$cov" | sed -E 's/.*obligations?: ([0-9]+) proved, ([0-9]+) refuted, ([0-9]+) unknown.*/\1/')
  cr=$(printf '%s\n' "$cov" | sed -E 's/.*obligations?: ([0-9]+) proved, ([0-9]+) refuted, ([0-9]+) unknown.*/\2/')
  cu=$(printf '%s\n' "$cov" | sed -E 's/.*obligations?: ([0-9]+) proved, ([0-9]+) refuted, ([0-9]+) unknown.*/\3/')
  copen=$((cr + cu))
  # What a claims module must not hold (the claims-only rule and the red on an unreadable line are choices,
  # decided by Claude 2026-12-02, pending Meng's review). `l4 prove` prints "N decided by evaluation" in every
  # coverage line, even when N is 0, so a line without it has been reworded. It prints "N #ASSERT REFUSED" in
  # the `not attempted:` line only when N is above 0, so there its absence means zero, and the line itself
  # must be there, with its fixed "#ASSERTs in imported files" item. Its `N #ASSERT:` counts the #ASSERTs it
  # read, the refused ones left out. Every directive in the module must be one of those: the token count
  # described under LIMITS OF THE COUNT in the header is compared with cn alone (a module with an
  # #ASSERT REFUSED is already red above, through cref), so that an #EVAL that errors, which l4 prove never
  # runs and does not report, and an #ASSERT REFUSED that a reworded line fails to report, are both caught
  # (`;` and a line break between #ASSERT and REFUSED included).
  cdec=$(printf '%s\n' "$cov" | sed -n -E 's/^coverage: [0-9]+ #ASSERT: ([0-9]+) decided by evaluation.*/\1/p')
  cn=$(printf '%s\n' "$cov" | sed -n -E 's/^coverage: ([0-9]+) #ASSERT: .*/\1/p')
  nat="$(printf '%s\n' "$pout" | grep -a -E '^not attempted: .*#ASSERTs in imported files' | head -n 1)"
  cref=$(printf '%s\n' "$nat" | grep -a -oE '[0-9]+ #ASSERT REFUSED' | head -n 1 | grep -a -oE '^[0-9]+'); cref=${cref:-0}
  ctok=$(sed -E 's/--.*$//' "$f" | grep -a -o -E '#(EVALTRACE|EVAL|CHECK|TRACE|ASSERT)' | wc -l | tr -d ' ')
  # A `--` that is not a comment, before a `;` and a directive on one line (the header's LIMITS OF THE COUNT).
  chide=$(grep -a -c -E -- '--.*(["`]|-\}|>>|\]).*;.*#(EVALTRACE|EVAL|CHECK|TRACE|ASSERT)' "$f")
  unreadable=""
  if ! whole_number "$cdec" || ! whole_number "$cn"; then
    unreadable="no 'N #ASSERT: M decided by evaluation' in it"
  elif [ -z "$nat" ]; then
    unreadable="no 'not attempted:' line with its '#ASSERTs in imported files' item"
  fi
  verdict=""
  if [ -n "$unreadable" ]; then
    verdict="RED: could not read the coverage line ($unreadable); l4 prove's wording may have changed, so read its output yourself"
  elif [ $((cdec + cref)) -gt 0 ]; then
    verdict="RED: a *-properties.l4 module holds claims only (step 6a): $cdec concrete #ASSERT and $cref #ASSERT REFUSED are decided by evaluation or not attempted; move them to a tests module, or rename this module if it is not a claims module (the suffix is reserved)"
  elif [ "$ctok" -gt "$cn" ]; then
    verdict="RED: a *-properties.l4 module holds claims only (step 6a): it has $ctok directives (#EVAL, #TRACE, #CHECK or #ASSERT) but l4 prove took only $cn of them as claims; move the rest to a tests module, or rename this module if it is not a claims module (the suffix is reserved). A directive inside a block or // comment, a string or a backtick name is counted here and not by l4 prove, so this may be a false RED"
  elif [ "$ctok" -lt "$cn" ]; then
    verdict="RED: could not count the directives: check.sh counts $ctok (#EVAL, #TRACE, #CHECK or #ASSERT, each '--' comment tail removed) and l4 prove read $cn; a '--' that is not a comment (inside a block comment, a string or a backtick name) cuts its line short, so read the module yourself"
  elif [ "$chide" -gt 0 ]; then
    verdict="RED: could not count the directives of this module: a '--' that is not a comment hides a later directive from the count; read the module yourself, or rename it if it is not a claims module"
  elif [ $((cp + copen)) -eq 0 ]; then
    verdict="RED: no claim was sent to the solver, so nothing was proved"
  elif [ "$copen" -ne "$cexp" ]; then
    verdict="RED: $copen claim(s) not proved, expected $cexp"
  elif [ "$prc" -eq 2 ] && [ "$cr" -eq 0 ]; then
    verdict="RED: the evaluator found an assertion false or saw it raise (l4 prove exit 2)"
  fi
  printf '%-40s %7d %8d %8d %9d' "$m" "$cp" "$cr" "$cu" "$cexp"
  if [ -n "$verdict" ]; then printf '   %s\n' "$verdict"; status=1; else printf '\n'; fi
  # The claims that were not proved, and the assertions decided by evaluation, with the line under each
  # (a counterexample, or the reason), so that a red row can be read without running l4 prove again.
  # Showing the decided ones, and the echo of L4_PROVE_ARGS below, are choices (decided by Claude 2026-12-02, pending Meng's review).
  shown="$(printf '%s\n' "$pout" | grep -a -A2 -E '^  (refuted|unknown|decided)' | grep -a -v -E '^(--|  proved|coverage:|not attempted:|solver:)' | cut -c1-200)"
  nshown=$(printf '%s\n' "$shown" | grep -a -c .)
  if [ "$nshown" -gt 0 ]; then
    printf '%s\n' "$shown" | head -n 12 | sed 's/^/    /'
    [ "$nshown" -le 12 ] || printf '    (+%d more lines)\n' $((nshown - 12))
  fi
  csolver="$(printf '%s\n' "$pout" | grep -a -E '^solver:' | head -n 1)"
  [ -z "$csolver" ] || printf '    %s\n' "$csolver"
  [ -z "$PROVE_ARGS" ] || printf '    l4 prove arguments (L4_PROVE_ARGS): %s\n' "$PROVE_ARGS"
done
if [ "$claims_n" -gt 0 ]; then
  echo "(claims modules are not run with l4 run and not run on main: a section GIVEN is rejected by main, and main builds 98 and 112 have no prove command (measured), 110 not run. An unknown is not a pass; read the verdict lines yourself)"
fi

if [ "$TARGET" = main ]; then
  if [ "$differ" -eq 0 ]; then
    echo "(target main: every module has the same four counts on the main build. That rules out a module main rejects and a difference an assertion shows; it does not see a different TRACE outcome, or any difference no assertion exercises)"
  else
    echo "(target main: $differ module(s) read differently on main, so this encoding is not readable by main as it stands; see references/dialects.md in the writing-l4-rules skill, or set L4_TARGET=unstable if the brief says the target is unstable)"
  fi
fi
exit $status
