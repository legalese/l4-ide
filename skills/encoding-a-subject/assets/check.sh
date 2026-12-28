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
# A `NOTE:` line (an assertion that read a value that took its default) also moves the message
# below `Message:`; l4-cli-test runs this script on a module with both layouts.
#
# WHAT IT WRITES DOWN. A run that gets to the end records which l4 builds did the checking, in a list
# `checked_with` in DIR/encoding.json (DIR is the folder whose modules it ran, which is the folder this script is in
# unless you give another): one row for your l4 (role `writer`) and, with the target main, one for the main build
# (role `main-check`). A row holds `build` (the first line of `l4 --version`, with trailing whitespace stripped),
# `commit` (the short commit that line names, or null), `role`, `target`, `checked_at` (the UTC date), `basis` (always
# `measured`), `clean` and `modules_sha256`. `modules_sha256` is the lowercase hex sha256 of the checked .l4 files,
# sorted by basename in byte order (as with `LC_ALL=C sort`, not the shell's glob order), each contributing its
# basename, a NUL byte, its bytes and a NUL byte, so a row can be told from a later state of the modules. It is taken
# before the first module runs and again when the run ends; if the two differ (a module was added, removed or edited
# during the run) no row is written, and one line on stderr says so. For `writer`, `clean` is true when every module met the exit-status test above on
# that build's own counts (no error but the expected failed assertions, no refused assertion, exactly the expected
# failures) and your l4's `run` printed what a real `l4 run` prints for every module (a crash or empty output is not
# clean, though it leaves the exit status alone). For `main-check` it is true when the same holds of the main counts
# and every module read the same on main (not timed out, not different). A row is replaced when its `build` and
# `role` are already in the list, and other rows are kept, so a rerun does not pile up rows. Only `checked_with` is
# touched: the rest of the file is kept byte for byte, apart from a comma and the new key when the list is new. A
# build whose `--version` says `dev` (a working tree), fails, or prints something that is not a build line gets NO
# row of its own, and a line on stderr says so: a row that names nothing is worse than none. The other build's row is
# still written. With no encoding.json in DIR, or no python3, or a `checked_with` that is not a list, or an
# encoding.json that is not writable or has other hard links (replacing it would break them), nothing is written and
# one line on stderr says why. Recording never changes the exit status, and a run that ends early (exit 2, a signal)
# writes nothing. When rows are written, one line on stdout begins `checked_with:`; it names the file as
# `encoding.json`, never by its path, because encoders paste this output into NOTES.md.
# `l4_version` in encoding.json is an older, coarser field (an extension release, not a compiler build).
#
# Usage:  check.sh [DIR]          (DIR defaults to the directory this script is in)
# Env:    L4         the l4 binary you write with        (default: `l4` on PATH)
#         L4_TARGET  main | unstable                    (default: main)
#                    `unstable` skips the main check and says so on stderr; stdout and the exit
#                    status are then what this script printed before the target check existed,
#                    plus the one `checked_with:` line when rows were written.
#         L4_MAIN    the path of a main-build l4         (default: whatever fetch-main-l4.sh,
#                    next to this script, prints: the newest main build, cached)
#         L4_FETCH   a fetch-main-l4.sh somewhere else   (default: next to this script)
#         L4_MAIN_BUILD  a main build number for fetch-main-l4.sh to fetch instead of the newest
#                    (ignored, with a line on stderr, when L4_MAIN is set: it is read only when L4_MAIN is not)
#         L4_MAIN_TIMEOUT  seconds each module may take on the main build (default: 300; 0 = no limit).
#                    A module that main cannot finish in that time is red: main is the compiler
#                    that has to read it. Your own l4 is never timed.
#
# Exit status: 0 only when no module has an error other than its expected failed
# assertions, no assertion refused, each module fails exactly as often as
# expected_failed says, and (target main) every module reads the same on main.
# 2 when a step could not be run: no l4, a bad L4_TARGET, or target main and no main binary.
# A run with a step missing is not a full check, so it does not return 0 or 1.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR="${1:-$HERE}"
L4="${L4:-l4}"
TARGET="${L4_TARGET:-main}"
MAIN_TIMEOUT="${L4_MAIN_TIMEOUT:-300}"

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
  # a here-string, not a pipe: grep -q quits at the first match, and a writer feeding it a large output then fails with a Broken pipe
  grep -a -q -E '^(Checking succeeded|File:|Evaluation\[)' <<<"$1"
}

expected_failed() {
  case "$1" in
    # tests-red.l4) echo 3 ;;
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

# --- checked_with: the python that records, and the digest of the modules before the first one runs -----
# The digest is taken here and again when the run ends: a module added, removed or edited in between means a row
# could not say which modules were checked, so none is written.
checked_with_py() {
  IFS= read -r -d '' PY <<'PYEOF'
import hashlib, json, os, re, shutil, sys, tempfile

BUILD_LINE = re.compile(r"^[^\s()]+ \(([^()]*)\)$")
SHORT_COMMIT = re.compile(r"^[0-9a-f]{7,40}$")


class Fail(Exception):
    pass


def attempt(what, fn):
    """Run fn(). An OSError becomes a Fail that says what was being done and why, and names no path."""
    try:
        return fn()
    except OSError as e:
        raise Fail("%s: %s" % (what, e.strerror or "failed"))


def read_bytes(path):
    with open(path, "rb") as f:
        return f.read()


def replace_file(fd, tmp, real, data):
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    shutil.copymode(real, tmp)
    os.replace(tmp, real)


def row_for(role, rc, line, clean, envname, target, date):
    """The row for one build, or None after saying on stderr why there is none."""
    line = line.rstrip()
    m = BUILD_LINE.match(line)
    if rc != "0" or not line:
        why = "l4 --version fails or prints nothing"
    elif line == "dev":
        why = "l4 --version says dev"
    elif not m:
        why = "l4 --version prints something that is not a build line"
    else:
        parts = [p.strip() for p in m.group(1).split(",")]
        commit = next((p for p in parts[1:] if SHORT_COMMIT.match(p)), None)
        return {
            "build": line,
            "commit": commit,
            "role": role,
            "target": target,
            "checked_at": date,
            "basis": "measured",
            "clean": clean == "1",
        }
    print("checked_with: no row written for %s: %s; point %s at a prerelease or main build to record one" % (role, why, envname), file=sys.stderr)
    return None


def json_type(v):
    return {dict: "an object", str: "a string", bool: "a boolean", int: "a number", float: "a number", type(None): "null"}.get(type(v), "a " + type(v).__name__)


def modules_digest(directory):
    """sha256 of the .l4 files the run covers (`*.l4`, no dotfiles), by basename in byte order: name, NUL, bytes, NUL."""
    h = hashlib.sha256()
    names = attempt("cannot list the folder of the modules", lambda: os.listdir(directory))
    for name in sorted((n for n in names if n.endswith(".l4") and not n.startswith(".")), key=os.fsencode):
        data = attempt("cannot read module %s" % name, lambda: read_bytes(os.path.join(directory, name)))
        h.update(os.fsencode(name) + b"\0" + data + b"\0")
    return h.hexdigest()


def dump(value, base, unit, nl):
    # json.dumps puts a raw newline only where it indents; newlines inside strings are escaped
    return json.dumps(value, indent=unit, ensure_ascii=False).replace("\n", nl + base)


def splice(text, rows):
    doc = json.loads(text)
    if not isinstance(doc, dict):
        raise Fail("the top level of encoding.json is not an object")
    dec = json.JSONDecoder()
    n = len(text)

    def skip(i):
        while i < n and text[i] in " \t\r\n":
            i += 1
        return i

    i = skip(0)
    opener = i
    i = skip(i + 1)
    members = []  # (key, start of key, start of value, end of value)
    while text[i] != "}":
        ks = i
        key, i = dec.raw_decode(text, i)
        i = skip(i)
        vs = skip(i + 1)
        _, ve = dec.raw_decode(text, vs)
        members.append((key, ks, vs, ve))
        i = skip(ve)
        if text[i] == ",":
            i = skip(i + 1)
    if not members or [m[0] for m in members] != list(doc.keys()):
        raise Fail("cannot find the members of encoding.json reliably (no members, or a repeated key)")
    lead = re.fullmatch(r"[ \t]*(\r?\n)([ \t]*)", text[opener + 1 : members[0][1]])
    if not lead:
        raise Fail("encoding.json does not have one member to a line")
    nl, unit = lead.group(1), lead.group(2)
    have = [m for m in members if m[0] == "checked_with"]
    if "checked_with" in doc and not isinstance(doc["checked_with"], list):
        raise Fail("checked_with in encoding.json is %s, not a list; rename or remove it, then rerun" % json_type(doc["checked_with"]))
    merged = list(doc.get("checked_with", []))
    for r in rows:
        for j, e in enumerate(merged):
            if isinstance(e, dict) and e.get("build") == r["build"] and e.get("role") == r["role"]:
                merged[j] = r
                break
        else:
            merged.append(r)
    if have:
        _, ks, vs, ve = have[0]
        sol = text.rfind("\n", 0, ks) + 1
        base = text[sol:ks] if not text[sol:ks].strip(" \t") else unit
        new = text[:vs] + dump(merged, base, unit, nl) + text[ve:]
    else:
        end = members[-1][3]
        new = text[:end] + "," + nl + unit + '"checked_with": ' + dump(merged, unit, unit, nl) + text[end:]
    want = dict(doc)
    want["checked_with"] = merged
    got = json.loads(new)
    if got != want or list(got.keys()) != list(want.keys()):
        raise Fail("the edit did not come out as planned, so it was not written")
    return new


def main(argv):
    if argv[0] == "digest":  # the digest of the modules before the run, for check.sh to hold on to
        print(modules_digest(argv[1]))
        return
    path, target, date, pre = argv[1:5]
    spec = argv[5:]
    rows = []
    for k in range(0, len(spec), 5):
        row = row_for(*spec[k : k + 5], target, date)
        if row:
            rows.append(row)
    if not rows:
        return
    now = modules_digest(os.path.dirname(path) or ".")
    if not pre:
        raise Fail("the .l4 files could not be read before the run, so no row can say which modules were checked")
    if now != pre:
        raise Fail("the .l4 files changed while the checks ran (one was added, removed or edited), so no row can say which modules were checked")
    for r in rows:
        r["modules_sha256"] = pre
    real = os.path.realpath(path)
    text = attempt("cannot read encoding.json", lambda: read_bytes(real)).decode("utf-8")
    new = splice(text, rows)
    if new != text:
        if not os.access(real, os.W_OK):
            raise Fail("encoding.json is not writable, so it was left unchanged")
        if attempt("cannot examine encoding.json", lambda: os.stat(real)).st_nlink > 1:
            raise Fail("encoding.json has other hard links, which replacing it would break, so it was left unchanged")
        fd, tmp = attempt("cannot create a temporary file beside encoding.json", lambda: tempfile.mkstemp(prefix=".encoding.json.", dir=os.path.dirname(real)))
        try:
            attempt("cannot replace encoding.json", lambda: replace_file(fd, tmp, real, new.encode("utf-8")))
        except BaseException:
            if os.path.exists(tmp):
                os.unlink(tmp)
            raise
    print("checked_with: recorded %d row(s) in encoding.json: %s" % (len(rows), "; ".join("%s %s, clean=%s" % (r["role"], r["build"], str(r["clean"]).lower()) for r in rows)))


try:
    main(sys.argv[1:])
except Fail as e:
    print("checked_with: no row written: %s" % e, file=sys.stderr)
except OSError as e:
    # not expected: the wrappers above catch each OSError that can happen. Name the file, never its path: this output is pasted into NOTES.md
    print("checked_with: no row written: %s: %s%s" % (type(e).__name__, e.strerror or "failed", " (%s)" % os.path.basename(e.filename) if isinstance(e.filename, str) else ""), file=sys.stderr)
except Exception as e:
    print("checked_with: no row written: %s: %s" % (type(e).__name__, e), file=sys.stderr)
PYEOF
}
cw_pre=""
if [ -f "$DIR/encoding.json" ] && command -v python3 >/dev/null 2>&1; then
  checked_with_py
  cw_pre="$(python3 -I -c "$PY" digest "$DIR" 2>/dev/null)" || cw_pre=""
fi

status=0 total_err=0 total_ok=0 total_bad=0 total_ref=0 n=0
m_err=0 m_ok=0 m_bad=0 m_ref=0 differ=0
w_clean=1 m_clean=1   # for the checked_with rows: your l4's own counts, and the main build's counts and verdicts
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
  [ $((err - bad)) -eq 0 ] && [ "$ref" -eq 0 ] && [ "$bad" -eq "$exp" ] || { status=1; w_clean=0; }
  produced_output "$out" || w_clean=0   # a crash or empty output counts zero everywhere; that is not a clean module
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
    [ "$verdict" = same ] || { status=1; differ=$((differ + 1)); m_clean=0; }
    [ $((merr - mbad)) -eq 0 ] && [ "$mref" -eq 0 ] && [ "$mbad" -eq "$exp" ] || m_clean=0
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
if [ "$TARGET" = main ]; then
  if [ "$differ" -eq 0 ]; then
    echo "(target main: every module has the same four counts on the main build. That rules out a module main rejects and a difference an assertion shows; it does not see a different TRACE outcome, or any difference no assertion exercises)"
  else
    echo "(target main: $differ module(s) read differently on main, so this encoding is not readable by main as it stands; see references/dialects.md in the writing-l4-rules skill, or set L4_TARGET=unstable if the brief says the target is unstable)"
  fi
fi

# --- the duty check: counted, never failed ------------------------------------------------------------
# bare-duties.py, when it is beside this script, counts the duty rules that take no input and test nothing, and how many of those
# have a function of the same lines beside them that no duty calls. It prints one line and cannot change $status.
# CHECK_DUTIES=none skips it. It needs python3 and an l4 whose `ast` prints the parse.
if [ "${CHECK_DUTIES:-}" != none ] && [ -f "$HERE/bare-duties.py" ]; then
  if command -v python3 >/dev/null 2>&1; then
    echo "(duty check) $(python3 "$HERE/bare-duties.py" --l4 "$L4" --quiet "$DIR" 2>&1 | tail -n 1)"
  else
    echo "(duty check) not made: python3 is not installed" >&2
  fi
fi

# --- write down which builds did the checking (the header says what, and when it does not) ----------
# Everything here goes to stderr except the one summary line, and nothing here can change $status.
# The edit is a splice, not a rewrite: python3 finds where the top-level `checked_with` value is (or where a new
# key would go, after the last member) and replaces only that stretch of the file, so every other byte of
# encoding.json, its key order, its indent and whether it ends in a newline, is what it was.
record_checked_with() {
  local ej="$DIR/encoding.json" today wout wrc wver
  if [ ! -f "$ej" ]; then
    echo "checked_with: nothing recorded: there is no encoding.json beside the modules to record the builds in." >&2
    return 0
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "checked_with: no row written: python3 is needed to edit encoding.json and was not found on PATH." >&2
    return 0
  fi
  today="$(date -u +%Y-%m-%d)"
  wrc=0; wout="$("$L4" --version 2>/dev/null </dev/null)" || wrc=$?
  wver="$(printf '%s\n' "$wout" | tr -d '\000\r' | head -n 1)"
  local args=(writer "$wrc" "$wver" "$w_clean" L4)
  if [ "$TARGET" = main ]; then
    args+=(main-check 0 "$MAIN_VERSION" "$m_clean" L4_MAIN)
  fi
  checked_with_py
  python3 -I -c "$PY" record "$ej" "$TARGET" "$today" "$cw_pre" "${args[@]}"
  return 0
}
record_checked_with
exit $status
