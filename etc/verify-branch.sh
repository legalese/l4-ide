#!/bin/bash
#
# verify-branch.sh — run the pre-push gate against ONE worktree, named explicitly.
#
# WHY THIS EXISTS
#   The gate in CLAUDE.md §3 is half a dozen commands with two environment
#   requirements, and it was being reassembled by hand every time. On 2026-09-08
#   a single session hand-assembled it four times and omitted the `cd` in two of
#   them, so the build ran in whichever worktree the shell happened to be in.
#   Both runs went green, and both were green about the wrong tree. One was
#   caught only because the example count of the wrong tree happened to differ.
#
#   The cwd of a Bash tool call is not stable between calls in agent harnesses,
#   so "remember to cd first" is not a control. Here the worktree is a REQUIRED
#   ARGUMENT: there is nothing to forget, and the tree that was actually tested
#   is printed at the top and the bottom of every run, so a truncated log still
#   says which one it was.
#
# USAGE
#   etc/verify-branch.sh [--quick] [--serial] [--base <ref>] <absolute-worktree-path>
#
#     --quick        skip jl4-test (602 s on nye alone, as one process, 2026-12-02), which is also what
#                    checks that every corpus file has its goldens and that they match. Everything else still runs.
#     --serial       run the test suites one after another. The default runs them at
#                    the same time, after one serial build of all of them, because
#                    two cabal processes that BUILD in one worktree corrupt each
#                    other (AGENTS.md §2.1). A `cabal test` of a suite that was just
#                    built should have nothing to compile (nothing here checks it),
#                    and that several are safe together is what two full runs showed
#                    (AGENTS.md §3.0), not a proof; l4-cli-test itself calls `cabal
#                    list-bin`. --serial also runs jl4-test as one `cabal test` process
#                    instead of four slices, and skips the slice check, so a failure that
#                    goes away under it came from the suites running together or from the slicing.
#     --base <ref>   what to diff against for changed-file checks and commit
#                    trailers. Default origin/unstable.
#
#   Exits 0 only if every check that ran passed. Any failure is fatal and named
#   in the summary table. A test suite that fails keeps its full log, and the
#   run prints the log's path and the failing examples; passing suites' logs go.
#
# CONDITIONAL PROBES — each runs only when the diff against --base touches what
# it guards, and each came from a review the test suites had passed
# (specs/todo/MAIN-PRE-REVIEW.md):
#   (a) jl4-core/src/L4/Parser*: `l4 check` CPU time at 1,000 and 4,000 lines
#       (etc/probe-parse-scaling.mjs). FAIL above a ratio of 8.
#   (b) jl4-service/: the same calls before and after a restart, with the
#       service started on 127.0.0.1 only, when it has --host
#       (etc/probe-service-restart.mjs).
#       FAIL on any difference, or if the service answers outside loopback.
#       A `WARN:` line from the probe (a binary without --host, or a machine
#       with no non-loopback IPv4 address: the listener was not checked) does
#       not fail the step, and is copied into the summary.
#   (c) jl4/tests-cli/: new assertions comparing output without dropping '\r'
#       (etc/probe-cli-crlf.mjs). WARN only: it reads text, not behaviour.
#
# OPTIONAL — the laws of ROR and RAND, for work on the rule that cards OR1 and OR2 order
# (specs/todo/NORM-LOG-SPEC.md; ruled there, and not built on 2027-01-02):
#   ROR_LAWS=<folder> ROR_END=<program> etc/verify-branch.sh ...
#   ROR_LAWS is the folder of the tests (it holds run.py) and ROR_END the model that they compare `l4` with.
#   Both are kept outside this repository. With neither set the step is skipped, and the summary says so;
#   with one of them, or a path that is not there, it FAILS. It runs some 7,300 cases through a copy of
#   this worktree's `l4` after the suites (4 to 8 minutes on nye at a load of 11 to 23, 2027-01-02). An `l4` from
#   before the rule fails it, as it should, so set them only on a branch that builds the rule.
#   Green does not mean that all of OR1 is met: the tests look at what `l4 run` prints, and not at an answer that only
#   an IF, an #ASSERT, `l4 batch` or an export reads (OR1, condition 1). Their README lists that, and what they assume.
#
# WHAT IT DOES NOT CHECK — stated because a green run must not be mistaken for
# CI. See the memory note "local gate is not CI".
#   Test suites NOT run here, although CI runs `cabal test all`: jl4-lsp-test,
#   jl4-mlir-test, jl4-websessions-test, jl4-proleg-burden, jl4-proleg-roundtrip.
#   Named as suites on purpose — this list used to say only `jl4-mlir`, between
#   the WASM build and Nix, where it read as the MLIR backend among build targets
#   rather than as a suite among suites, so five missing suites looked like one.
#   Also not run: DMN engine harnesses, the `go` selftest, the WASM build, Nix,
#   and TypeScript. A PR that passes this can still go red in CI on any of those.
#
set -uo pipefail

QUICK=0
SERIAL=0
BASE=origin/unstable
WT=""

while [ $# -gt 0 ]; do
  case "$1" in
    --quick) QUICK=1; shift ;;
    --serial) SERIAL=1; shift ;;
    --base)  BASE="${2:-}"; [ -n "$BASE" ] || { echo "--base needs a ref" >&2; exit 2; }; shift 2 ;;
    -h|--help) sed -n '3,/^# WHAT IT DOES NOT CHECK/p' "$0" | sed '$d'; exit 0 ;;
    -*) echo "unknown flag: $1" >&2; exit 2 ;;
    *)  [ -z "$WT" ] || { echo "give exactly one worktree path" >&2; exit 2; }; WT="$1"; shift ;;
  esac
done

[ -n "$WT" ] || { echo "usage: $0 [--quick] [--serial] [--base <ref>] <absolute-worktree-path>" >&2; exit 2; }

# An absolute path is the whole point: a relative one would be resolved against
# whatever directory the caller happens to be in, which is the bug this script
# exists to remove.
case "$WT" in
  /*) ;;
  *) echo "FATAL: worktree path must be absolute, got '$WT'" >&2; exit 2 ;;
esac
[ -d "$WT" ] || { echo "FATAL: no such directory: $WT" >&2; exit 2; }
git -C "$WT" rev-parse --git-dir >/dev/null 2>&1 || { echo "FATAL: not a git worktree: $WT" >&2; exit 2; }

HEAD_SHA=$(git -C "$WT" rev-parse --short HEAD)
BRANCH=$(git -C "$WT" branch --show-current)
LIBS="$WT/jl4-core/libraries"
export JL4_LIBRARY_PATH="$LIBS"

banner() {
  echo "────────────────────────────────────────────────────────────────────"
  echo "  worktree : $WT"
  echo "  branch   : ${BRANCH:-<detached>}   HEAD $HEAD_SHA"
  echo "  base     : $BASE ($(git -C "$WT" rev-parse --short "$BASE" 2>/dev/null || echo '?'))"
  echo "  libs     : $JL4_LIBRARY_PATH"
  echo "────────────────────────────────────────────────────────────────────"
}
banner

RESULTS=()
FAILED=0
step() { # step <label> <command...>
  local label="$1"; shift
  printf '\n=== %s ===\n' "$label"
  if "$@"; then
    RESULTS+=("PASS  $label"); return 0
  else
    RESULTS+=("FAIL  $label"); FAILED=1; return 1
  fi
}
note() { RESULTS+=("      $*"); }

# ---------------------------------------------------------------- pre-flight
# Concurrent cabal invocations inside ONE worktree corrupt each other and
# produce a phantom `renameFile:renamePath ... .o.tmp does not exist` that reads
# as a code error and is not (CLAUDE.md §2.1). Refuse rather than produce one.
if pgrep -f "$WT.*cabal|cabal.*$WT" >/dev/null 2>&1; then
  echo "FATAL: a cabal process is already running in this worktree." >&2
  echo "       One at a time, or you get phantom .o.tmp errors." >&2
  exit 3
fi

# An `l4` already on PATH does not matter to this script: the docs step below
# puts a copy of this worktree's own build first on PATH.

# `*.evaldiff.l4` sit inside the corpus globs and would be goldened if committed.
STRAY=$(find "$WT/jl4" "$WT/jl4-core" -name '*.evaldiff.l4' 2>/dev/null | head -5)
if [ -n "$STRAY" ]; then
  echo "FATAL: stray .evaldiff.l4 files present — they are inside corpus globs:" >&2
  echo "$STRAY" | sed 's/^/       /' >&2
  exit 3
fi

# ---------------------------------------------------------------- logs
# Each test suite's output, and the build's, goes to a log in a directory made
# for this run. A suite that passes deletes its log. A suite that fails keeps it, prints its
# path and the failing examples, and the summary names it again.
#
# The log's path is chosen HERE and handed to the step. Until 2026-10-08 each
# step's `bash -c "..."` named its own file, /tmp/vb-<suite>.$$, where $$ was
# the inner bash's pid, while the cleanup at the end removed /tmp/vb-<suite>.$$
# with this script's pid. The two never matched, so every run left its logs
# behind (about 300 files and 30 MB in /tmp when it was noticed), and nothing
# pointed at a failing suite's log, the one file worth reading.
LOGDIR=$(mktemp -d "${TMPDIR:-/tmp}/verify-branch.XXXXXX") \
  || { echo "FATAL: cannot create a log directory" >&2; exit 2; }
KEPT=()
# The probes below run copies of the built binaries, kept here and always removed.
PROBEDIR=$(mktemp -d "${TMPDIR:-/tmp}/verify-branch-probe.XXXXXX") \
  || { echo "FATAL: cannot create a probe directory" >&2; exit 2; }
# The suites and the static checks run in the background, and a background job in a script ignores
# Ctrl-C and survives a TERM sent to the script alone: left alone it would go on writing into the
# directory removed below, and a rerun would start a build beside it. So on any exit every job still
# running is stopped, with everything it started, by PID and never by name (other sessions share `cabal`).
descendants() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do descendants "$c"; echo "$c"; done; }
stop_jobs() { local j; for j in $(jobs -p); do kill "$j" $(descendants "$j") 2>/dev/null; done; return 0; }
# On any exit, Ctrl-C included, the jobs stop, and the log directory goes unless a failed suite's log is in it.
# Signals are ignored while it runs, so that a second Ctrl-C cannot cut it short. A job that ignores TERM would
# outlive the script: there is no escalation to KILL.
cleanup() { trap '' INT TERM; stop_jobs; rm -rf "$PROBEDIR"; [ "${#KEPT[@]}" -gt 0 ] || rm -rf "$LOGDIR"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# A suite is started (its `cabal test` writes the log), then reported (the
# summary lines, the verdict, the failing examples). Splitting the two lets the
# suites run at the same time and still be reported in a fixed order.
suite_start() { # suite_start <cabal test target | jl4-test:<slice>>
  local target="$1" log="$LOGDIR/$1.log"
  case "$target" in
    jl4-test:*)
      # One slice of the jl4-test examples, run from the built binary, because four `cabal test`
      # processes would write one test log. This is what `cabal test jl4-test` sets up for it:
      # the package directory as cwd, and the two data directories.
      shard_opts "${target#jl4-test:}"
      ( cd "$WT/jl4" && env jl4_datadir="$WT/jl4" jl4_core_datadir="$WT/jl4-core" \
          "$JL4_TEST_BIN" "${SHARD_OPTS[@]}" > "$log" 2>&1 \
        && echo "Test suite $target: PASS" >> "$log" ) & ;;
    *) ( cd "$WT" && cabal test "$target" > "$log" 2>&1 ) & ;;
  esac
  LAST_SUITE_PID=$!
  SUITE_PIDS="$SUITE_PIDS $!"
}
# jl4-test as four processes, chosen by hspec example path. Whatever the three named slices do not select
# lands in "rest", so no example is missed; the example counts are checked against hspec's own count below.
# Measured on nye (10 cores), 2026-12-02, one at a time; the measuring script's quiet check ran before each slice, but its reading was not saved, and the gaps before the runs (32, 0, 0, 0 and 60 s, against a 1200 s time-out) show that each start passed it: 602 s for one
# process, and 77, 78, 281 and 288 s for the four slices
# (canon, ok files outside canon, prettyLayout, everything else); the carried change recorded 299 s against 663-679 s earlier, with no date.
shard_opts() { # shard_opts <slice> sets SHARD_OPTS
  case "$1" in
    canon)        SHARD_OPTS=(--match "ok files/canon/") ;;
    oknotcanon)   SHARD_OPTS=(--match "ok files/" --skip "ok files/canon/") ;;
    prettylayout) SHARD_OPTS=(--match "prettyLayout round-trip") ;;
    rest)         SHARD_OPTS=(--skip "ok files/" --skip "prettyLayout round-trip") ;;
  esac
}
suite_report() { # suite_report <label> <cabal test target> <summary lines to show>
  local label="$1" target="$2" lines="$3" log="$LOGDIR/$2.log"
  printf '\n=== %s ===\n' "$label"
  grep -E 'examples,|PASS|FAIL' "$log" | tail -"$lines"
  if grep -q "$target: PASS" "$log"; then
    RESULTS+=("PASS  $label"); rm -f "$log"
    return 0
  fi
  RESULTS+=("FAIL  $label"); FAILED=1
  KEPT+=("$log")
  echo "  full log: $log"
  # hspec numbers each failure "  1) <the example's path>". A suite that did not
  # build, or crashed, has none, so show the end of its log instead.
  if grep -qE '^  [0-9]+\) ' "$log"; then
    grep -E '^  [0-9]+\) ' "$log" | head -20 | sed 's/^ */  failed: /'
  else
    tail -15 "$log" | sed 's/^/  | /'
  fi
  return 1
}
LAST_SUITE_PID=
SUITE_PIDS=""
# The suites, in report order: <label>|<cabal test target>|<summary lines to show>.
# jl4-service-test renders a state graph over the HTTP surface and asserts its captions
# (jl4-service/test/IntegrationSpec.hs). Added 2026-09-22: a caption change on
# lts/draw-what-it-means turned it red while this script stayed green, because it was not here.
SUITES=()
if [ "$QUICK" != 1 ]; then
  if [ "$SERIAL" = 1 ]; then SUITES+=("jl4-test (corpus goldens + round-trip)|jl4-test|3")
  else
    SUITES+=("jl4-test, slice canon|jl4-test:canon|3" "jl4-test, slice ok files outside canon|jl4-test:oknotcanon|3")
    SUITES+=("jl4-test, slice prettyLayout round-trip|jl4-test:prettylayout|3" "jl4-test, slice everything else|jl4-test:rest|3")
  fi
fi
# l4-lsp-test starts `l4 lsp` and talks to it (jl4/tests-lsp); its examples were jl4-lsp-test's
# until main's #1242, when the language server became a command of `l4`, so they are here as
# the three that start the server were not. jl4-lsp-test, which does not start it, is still not run here.
SUITES+=("l4-cli-test|l4-cli-test|2" "jl4-core-test|jl4-core-test|2" "jl4-service-test|jl4-service-test|2" "l4-lsp-test|l4-lsp-test|2")

# The build passes or fails on cabal's exit code. Until 2026-11-23 it failed on
# any output line containing "error" in any case and ignored the exit code, so
# it failed every build that compiled the module LSP.L4.BlockingErrors (added
# 2026-10-24), whose progress line is `Compiling LSP.L4.BlockingErrors`, and
# it would have passed a build that failed without printing the word. The
# output goes to a log in the run's directory, kept only if the build fails;
# GHC's own errors (`<file>:<line>:<col>: error:`) are shown from it.
build_all() {
  local log="$LOGDIR/build.log" rc
  ( cd "$WT" && cabal build all ) >"$log" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -f "$log"
    return 0
  fi
  KEPT+=("$log")
  echo "  cabal build all exited $rc; full log: $log"
  if grep -qE '^[^[:space:]].*: error:' "$log"; then
    grep -A8 -E '^[^[:space:]].*: error:' "$log" | head -60 | sed 's/^/  | /'
  else
    tail -15 "$log" | sed 's/^/  | /'
  fi
  return 1
}

# The test suites' own build, judged on cabal's exit code like build_all (the version this
# replaces grepped the output for "error" in any case and so failed any build that compiled
# a module with Error in its name, the bug build_all was changed for on 2026-11-23).
build_suites() { # build_suites <cabal target>...
  local log="$LOGDIR/build-suites.log" rc
  ( cd "$WT" && cabal build "$@" ) >"$log" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -f "$log"
    return 0
  fi
  KEPT+=("$log")
  echo "  cabal build of the test suites exited $rc; full log: $log"
  if grep -qE '^[^[:space:]].*: error:' "$log"; then
    grep -A8 -E '^[^[:space:]].*: error:' "$log" | head -60 | sed 's/^/  | /'
  else
    tail -15 "$log" | sed 's/^/  | /'
  fi
  return 1
}

# The checks below read files and run node or git, so they can run while the test suites do (see
# the gate section). One of them can reach cabal: with no copy of this worktree's own `l4` and none on
# PATH, doc/test-docs.sh asks `cabal list-bin jl4:l4` itself (doc/test-docs.sh:361-365), beside the suites.
static_checks() {
  # Citations INTO legalese/canon. Selftest first -- a checker's green means
  # nothing until something has shown it can go red. The sweep itself needs no
  # canon checkout for the file:line and assertion-count classes, which resolve
  # against the vendored mirror; NOTES.md section citations print as explicitly
  # unchecked when canon is absent, and CANON_DIR=... makes them checkable. This
  # gate does not pass --require, because a laptop without canon beside l4-ide is
  # a normal state and not a branch defect.
  step "check-canon-citations --selftest" bash -c "cd '$WT' && node etc/check-canon-citations.mjs --selftest"
  step "check-canon-citations" bash -c "cd '$WT' && node etc/check-canon-citations.mjs"

  # The vendored mirror under jl4/examples/canon/ must equal legalese/canon at the
  # pin (AGENTS.md §3.1). Nothing above looks at that: jl4-test compares the
  # mirror's files with the mirror's own goldens, so a mirror file edited together
  # with its golden stays green here and goes red only in CI's Canon Mirror job.
  # A merge makes exactly that edit, with no conflict, when one side moves a file
  # into the mirror and the other side edits it at its old path (measured
  # 2026-09-24 on #489). --check fetches canon at the pin; its exit 3 means canon
  # was unreachable, which offline is a normal state and not a branch defect, so
  # it is noted rather than failed.
  step "sync-canon --selftest" bash -c "cd '$WT' && node etc/sync-canon.mjs --selftest | tail -1; exit \${PIPESTATUS[0]}"
  printf '\n=== sync-canon --check (mirror = canon at the pin) ===\n'
  (cd "$WT" && node etc/sync-canon.mjs --check)
  case $? in
    0) RESULTS+=("PASS  sync-canon --check (mirror = canon at the pin)") ;;
    3) note "sync-canon --check SKIPPED: canon unreachable at the pin; CI's Canon Mirror job still runs it" ;;
    *) RESULTS+=("FAIL  sync-canon --check (mirror = canon at the pin)"); FAILED=1 ;;
  esac

  # doc/test-docs.sh type-checks every .l4 file under doc/ with the first `l4` on
  # PATH (doc/test-docs.sh:329). An installed one can be older than this tree and
  # reject syntax the tree has just added, which reads as a broken doc example
  # (AGENTS.md §3.1). So this step runs a COPY of this worktree's build, first on
  # PATH, as CI's Haskell job runs the tree's own build (pr-checks.yml). With no
  # build to copy it falls back to --no-l4, which checks links and orphans only,
  # and the summary says so. The copy is made before the suites start (HAVE_DOCS_L4,
  # below), because `cabal list-bin` is a cabal invocation.
  if [ "$HAVE_DOCS_L4" = 1 ]; then
    step "doc/test-docs.sh (this worktree's l4)" \
      bash -c "cd '$WT' && PATH='$DOCS_BIN':\"\$PATH\" ./doc/test-docs.sh 2>&1 | tail -6; exit \${PIPESTATUS[0]}"
  else
    step "doc/test-docs.sh --no-l4" bash -c "cd '$WT' && ./doc/test-docs.sh --no-l4 2>&1 | tail -6; exit \${PIPESTATUS[0]}"
    note "no built l4 to copy, so no .l4 file under doc/ was type-checked"
  fi

  # The norm-log oracle: a second program, written from the specification, says what the reads of the
  # norm log answer on some 490 small contracts, and this compares the copy of this worktree's build
  # with it, as CI's Haskell job does (pr-checks.yml, etc/norm-log-oracle/README.md). It runs beside the
  # test suites, so it starts two l4 processes at once and not one for each core. The selftest needs no l4.
  if ! command -v python3 >/dev/null 2>&1; then
    note "norm-log oracle SKIPPED: no python3 on PATH; CI's Haskell job still runs it"
  else
    step "norm-log oracle --selftest" bash -c "cd '$WT' && python3 etc/norm-log-oracle/ci.py --selftest"
    if [ "$HAVE_DOCS_L4" = 1 ]; then
      step "norm-log oracle, the fast set (this worktree's l4)" \
        bash -c "cd '$WT' && python3 etc/norm-log-oracle/ci.py --l4 '$DOCS_BIN/l4' --jobs 2 --timeout 60"
    else
      note "norm-log oracle SKIPPED: no built l4 to copy"
    fi
  fi

  # Prettier over the WHOLE repo trips on a missing workspace package in a fresh
  # worktree (`@repo/prettier-config` under ts-apps), which is an install gap and
  # not a formatting defect. Check the files this branch actually changed, and
  # only those that still exist: `--diff-filter=d` leaves out deletions, which
  # prettier would otherwise report as "No files matching the pattern".
  CHANGED=$(git -C "$WT" diff --name-only --diff-filter=d "$BASE"...HEAD 2>/dev/null | grep -E '\.(md|mjs|yml|yaml|json|ts|js|svelte)$' || true)
  if [ -n "$CHANGED" ]; then
    # shellcheck disable=SC2086
    step "prettier 3.4.2 (changed files)" bash -c "cd '$WT' && npx -y prettier@3.4.2 --check $(echo $CHANGED | tr '\n' ' ')"
  else
    note "prettier SKIPPED (no changed files it handles)"
  fi
}

# ---------------------------------------------------------------- the gate
step "cabal build all" build_all

if [ "$QUICK" = 1 ]; then
  note "jl4-test SKIPPED (--quick)"
fi

# The copy of this worktree's own `l4` for the doc check and the norm-log oracle (see static_checks). It is made
# here, in the foreground and before anything runs beside the test suites: `cabal list-bin`
# is a cabal invocation, and two of those in one worktree can corrupt each other (AGENTS.md §2.1).
DOCS_BIN="$PROBEDIR/docs-bin"
HAVE_DOCS_L4=0
if mkdir -p "$DOCS_BIN" && DOCS_L4=$(cd "$WT" && cabal list-bin exe:l4 2>/dev/null) \
   && [ -x "$DOCS_L4" ] && cp "$DOCS_L4" "$DOCS_BIN/l4"; then
  HAVE_DOCS_L4=1
fi

if [ "$SERIAL" != 1 ]; then
  # Their results come back through files: a background subshell cannot append to RESULTS.
  ( RESULTS=(); FAILED=0; static_checks
    printf '%s\n' "${RESULTS[@]}" > "$LOGDIR/static.results"; echo "$FAILED" > "$LOGDIR/static.failed" ) > "$LOGDIR/static.out" 2>&1 &
  STATIC_PID=$!
fi

if [ "$SERIAL" = 1 ]; then
  note "test suites ran one after another (--serial)"
  for spec in "${SUITES[@]}"; do
    IFS='|' read -r label target lines <<< "$spec"
    suite_start "$target"; wait "$LAST_SUITE_PID"
    suite_report "$label" "$target" "$lines"
  done
else
  # Build every suite once, here, so that no `cabal test` below has anything to compile.
  targets=(); for spec in "${SUITES[@]}"; do IFS='|' read -r _ target _ <<< "$spec"; t="${target%%:*}"
    case " ${targets[*]-} " in *" $t "*) ;; *) targets+=("$t") ;; esac; done
  if step "cabal build the test suites" build_suites "${targets[@]}"; then
    note "test suites ran at the same time (use --serial to run them one at a time)"
    JL4_TEST_BIN=""; JL4_TEST_COUNT=""
    case " ${targets[*]-} " in *" jl4-test "*)
      JL4_TEST_BIN=$(cd "$WT" && cabal list-bin jl4-test 2>/dev/null)
      # hspec's own count of the examples, to hold the four slices against.
      JL4_TEST_COUNT=$( [ -x "$JL4_TEST_BIN" ] && cd "$WT/jl4" && env jl4_datadir="$WT/jl4" jl4_core_datadir="$WT/jl4-core" "$JL4_TEST_BIN" --dry-run 2>&1 | grep -E '^[0-9]+ examples?' | tail -1 | cut -d' ' -f1)
      ;; esac
    if case " ${targets[*]-} " in *" jl4-test "*) [ -z "$JL4_TEST_COUNT" ] ;; *) false ;; esac; then
      RESULTS+=("FAIL  jl4-test: no built binary or no example count from --dry-run ($JL4_TEST_BIN)"); FAILED=1
    else
      # On a host with fewer than 8 cores the jl4-test slices run AFTER the other suites, not beside them:
      # on lhs (4 cores, Intel N150), in October, four slices beside jl4-service-test starved its batch
      # examples (forty cases through one capability, then against a fixed 30-second HTTP timeout), and
      # three of them failed in all four full-gate runs. nice -n 10 on the slices did not help (the load
      # average stayed near 3.5 of 4), so the cause is not CPU share alone. Since 2026-11-25 (8a59a7f56)
      # those examples take their limits from the machine, and this rule has not been re-measured since.
      # On 8 or more cores everything starts together.
      CORES=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
      for phase in 1 2; do
        SUITE_PIDS=""
        for spec in "${SUITES[@]}"; do IFS='|' read -r _ target _ <<< "$spec"
          late=0; case "$target" in jl4-test:*) [ "$CORES" -lt 8 ] && late=1 ;; esac
          [ "$late" = $((phase - 1)) ] && suite_start "$target"
        done
        # shellcheck disable=SC2086
        [ -z "$SUITE_PIDS" ] || wait $SUITE_PIDS
      done
      [ "$CORES" -lt 8 ] && [ -n "$JL4_TEST_COUNT" ] && note "jl4-test slices ran after the other suites ($CORES cores; they run beside them from 8)"
      if [ -n "$JL4_TEST_COUNT" ]; then
        SLICED=0
        for sl in canon oknotcanon prettylayout rest; do
          n=$(grep -E '^[0-9]+ examples?' "$LOGDIR/jl4-test:$sl.log" 2>/dev/null | tail -1 | cut -d' ' -f1); SLICED=$((SLICED + ${n:-0}))
          # `rest` takes whatever the three named slices do not, so a --match that stops naming a group
          # in jl4/tests/Main.hs would leave the counts adding up and the speed-up gone, unseen.
          if [ "${n:-0}" = 0 ] && [ "$sl" != rest ]; then
            RESULTS+=("FAIL  jl4-test slice $sl selected no examples: its --match no longer names a group in jl4/tests/Main.hs"); FAILED=1
          fi
        done
        if [ "$SLICED" = "$JL4_TEST_COUNT" ]; then RESULTS+=("PASS  jl4-test slices cover all $JL4_TEST_COUNT examples (hspec --dry-run)")
        else RESULTS+=("FAIL  jl4-test slices ran $SLICED examples; hspec counts $JL4_TEST_COUNT"); FAILED=1; fi
      fi
      for spec in "${SUITES[@]}"; do IFS='|' read -r label target lines <<< "$spec"; suite_report "$label" "$target" "$lines"; done
    fi
  else
    note "test suites NOT run: they did not build"
  fi
fi

# ---------------------------------------------------------------- probes
# Each probe guards a defect that a review of a main-bound PR found after every
# suite above had passed, and runs only when the diff touches what it guards
# (header; specs/todo/MAIN-PRE-REVIEW.md). They run copies of the binaries: a
# build in this worktree relinks the originals, and a half-written binary fails
# both sides of a before/after comparison alike (CLAUDE.md §3.2.1).
DIFF_FILES=$(git -C "$WT" diff --name-only "$BASE"...HEAD 2>/dev/null)
NOT_PROBED=()
snapshot() { # snapshot <exe> prints the path of a copy of the built exe
  local bin
  bin=$(cd "$WT" && cabal list-bin "exe:$1" 2>/dev/null) && [ -x "$bin" ] && cp "$bin" "$PROBEDIR/$1" && echo "$PROBEDIR/$1"
}

if echo "$DIFF_FILES" | grep -q '^jl4-core/src/L4/Parser'; then
  if L4_COPY=$(snapshot l4); then
    step "probe (a): l4 check time is linear in file length" \
      bash -c "cd '$WT' && node etc/probe-parse-scaling.mjs --selftest && node etc/probe-parse-scaling.mjs '$L4_COPY'"
  else RESULTS+=("FAIL  probe (a): no built l4 to time"); FAILED=1; fi
else NOT_PROBED+=("(a) parse time"); fi

if echo "$DIFF_FILES" | grep -q '^jl4-service/'; then
  if SVC_COPY=$(snapshot jl4-service); then
    PROBE_B_OUT="$PROBEDIR/probe-b.out"
    step "probe (b): jl4-service answers the same after a restart" \
      bash -c "cd '$WT' && node etc/probe-service-restart.mjs '$SVC_COPY' | tee '$PROBE_B_OUT'; exit \${PIPESTATUS[0]}"
    # The probe can pass without having checked the listener (a machine with no
    # non-loopback IPv4 address; a jl4-service without --host) and says so on a
    # line that starts with WARN:. The summary must not read as if it had.
    while IFS= read -r warn_line; do
      note "probe (b) $warn_line"
    done < <(grep '^WARN: ' "$PROBE_B_OUT" 2>/dev/null)
  else RESULTS+=("FAIL  probe (b): no built jl4-service to start"); FAILED=1; fi
else NOT_PROBED+=("(b) service restart"); fi

if echo "$DIFF_FILES" | grep -q '^jl4/tests-cli/'; then
  printf '\n=== probe (c): CLI tests that compare output without dropping \\r ===\n'
  if CRLF=$(cd "$WT" && node etc/probe-cli-crlf.mjs --selftest >/dev/null && node etc/probe-cli-crlf.mjs --base "$BASE" "$WT"); then
    echo "$CRLF"
    case "$CRLF" in
      *WARN:*) RESULTS+=("WARN  probe (c): $(echo "$CRLF" | grep -c '^  ') CLI-test line(s) may need '\\r' dropped; read them above") ;;
      *) RESULTS+=("PASS  probe (c): no new CLI-test comparison of raw output") ;;
    esac
  else echo "$CRLF"; RESULTS+=("FAIL  probe (c) could not run"); FAILED=1; fi
else NOT_PROBED+=("(c) CLI \\r"); fi
[ "${#NOT_PROBED[@]}" -eq 0 ] ||
  note "probes not run, the diff does not touch what they guard: $(printf '%s, ' "${NOT_PROBED[@]}" | sed 's/, $//')"

if [ "$SERIAL" = 1 ]; then
  static_checks
else
  wait "$STATIC_PID"
  cat "$LOGDIR/static.out"
  if [ -s "$LOGDIR/static.results" ] && [ -f "$LOGDIR/static.failed" ]; then
    while IFS= read -r r; do RESULTS+=("$r"); done < "$LOGDIR/static.results"
    [ "$(cat "$LOGDIR/static.failed")" = 1 ] && FAILED=1
  else
    # A background run that died before it wrote its results would otherwise pass, silently.
    RESULTS+=("FAIL  the file and node checks left no result (their background run died; see above)"); FAILED=1
  fi
fi

# ---------------------------------------------------------------- the laws of ROR and RAND (optional)
# They start four l4 processes at once, so they run after everything above has finished. `control` breaks every test
# on purpose first: a green run means something only if each test can fail.
if [ -z "${ROR_LAWS:-}" ] && [ -z "${ROR_END:-}" ]; then
  note "laws of ROR and RAND SKIPPED: ROR_LAWS and ROR_END are not set (see the top of this script)"
elif [ ! -f "${ROR_LAWS:-}/run.py" ] || [ ! -x "${ROR_END:-}" ]; then
  RESULTS+=("FAIL  laws of ROR and RAND: ROR_LAWS must name the folder that holds run.py, and ROR_END a program"); FAILED=1
elif [ "$HAVE_DOCS_L4" != 1 ]; then
  RESULTS+=("FAIL  laws of ROR and RAND: no built l4 to copy"); FAILED=1
else
  for laws_mode in control quick; do
    mkdir -p "$PROBEDIR/laws-$laws_mode"
    step "laws of ROR and RAND, $laws_mode (this worktree's l4)" \
      env L4="$DOCS_BIN/l4" LAWS_WORK="$PROBEDIR/laws-$laws_mode" python3 -I "$ROR_LAWS/run.py" "$laws_mode"
  done
  # Which tests and which model: a model built before the tests were changed would hold l4 to an older rule.
  if LAWS_AT=$(git -C "$ROR_LAWS" log -1 --format='%h of %cs' -- . 2>/dev/null) && [ -n "$LAWS_AT" ]; then
    [ -z "$(git -C "$ROR_LAWS" status --porcelain -- .)" ] || LAWS_AT="$LAWS_AT, with changes not committed"
  else LAWS_AT="a folder that is not in a git history"; fi
  note "the laws are those of $LAWS_AT"
  note "the model is ROR_END, git hash $(git hash-object "$ROR_END" | cut -c1-12), written $(date -r "$ROR_END" '+%Y-%m-%d %H:%M')"
fi

# ---------------------------------------------------------------- hygiene
printf '\n=== commit trailers ===\n'
# `Claude-Session:` names the Claude Code session behind a commit Claude co-authored, so only
# those commits are held to it. A commit with no Claude `Co-Authored-By:` line was written by
# hand and passes without either trailer.
MISSING=0
BYHAND=0
while IFS= read -r c; do
  [ -n "$c" ] || continue
  body=$(git -C "$WT" log -1 --format='%B' "$c")
  if ! printf '%s\n' "$body" | grep -qi '^Co-Authored-By: Claude'; then
    BYHAND=$((BYHAND + 1))
  elif ! printf '%s\n' "$body" | grep -q '^Claude-Session:'; then
    echo "  MISSING Claude-Session: $(git -C "$WT" log -1 --format='%h %s' "$c")"
    MISSING=1
  fi
done < <(git -C "$WT" rev-list --no-merges "$BASE".."$HEAD_SHA" 2>/dev/null)
[ "$BYHAND" -gt 0 ] && note "$BYHAND commit(s) without a Claude co-author: not held to Claude-Session"
if [ "$MISSING" = 1 ]; then RESULTS+=("FAIL  commit trailers"); FAILED=1
else echo "  every Claude-co-authored commit carries Claude-Session"; RESULTS+=("PASS  commit trailers"); fi

# `L4.Print` has TWO printers with different guards, and the round-trip property
# is weaker than it looks: a printer that drops a bracket emits source that
# parses, type-checks, and evaluates to a DIFFERENT answer. CLAUDE.md §3.2.1.
if git -C "$WT" diff --name-only "$BASE"...HEAD 2>/dev/null | grep -q 'L4/Print.hs'; then
  RESULTS+=("      L4/Print.hs CHANGED — run the §3.2.1 evaluation differential BY HAND;")
  RESULTS+=("      the round-trip property alone will not catch a re-association bug.")
fi

# ---------------------------------------------------------------- summary
echo
banner
echo "  RESULTS"
for r in "${RESULTS[@]}"; do echo "    $r"; done
if [ "${#KEPT[@]}" -gt 0 ]; then
  echo
  echo "  LOGS of the failed steps, kept:"
  for k in "${KEPT[@]}"; do echo "    $k"; done
fi
echo
echo "  NOT CHECKED — suites CI runs and this does not: jl4-lsp-test,"
echo "               jl4-mlir-test, jl4-websessions-test, jl4-proleg-burden,"
echo "               jl4-proleg-roundtrip."
echo "  NOT CHECKED — also: DMN engine harnesses, go selftest, WASM, Nix,"
echo "               TypeScript. A green run here is not a green CI."
echo "────────────────────────────────────────────────────────────────────"
exit "$FAILED"
