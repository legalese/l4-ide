#!/bin/sh
# Run every listing of this paper through `l4 run` and compare with what the
# paper says.  Usage: ./check.sh [L4]   (L4 defaults to `l4` on PATH)
#        ./check.sh [L4] --bless        rewrite expected/*.txt from this run
#
# For each file it checks: the exit code (0 unless the file says
# `-- EXPECT-EXIT: n`), that every #ASSERT is satisfied (unless the file says
# `-- EXPECT-PASSED: n`), the number of error diagnostics (`-- EXPECT-ERRORS: n`,
# default 0), and that the Result and Ledger blocks of the run equal expected/<file>.txt
# (the wall-clock `at=` stamp of a RECORD entry is scrubbed).
# It also checks that each `\lstinputlisting[lastline=N]` in the paper stops
# two lines above the file's SCAFFOLD marker, so the printed text is the
# checked text.
#
# The paper also prints excerpts of three files outside this directory:
# ../../jl4-proleg/l4/burden.l4, ../../jl4-proleg/examples/lease.pl and
# ../../jl4-proleg/src/L4/Proleg/Burden.hs.  burden.l4 is run here and must
# satisfy its four #ASSERTs with no error.  The two others are not run; if a
# file changes, re-read the `linerange` that prints it.
#
# Derived from ../../icail/listings/check.sh, with the paper's name changed, and with
# three differences: results() keeps the Ledger blocks (with the `at=` stamp scrubbed),
# where the hub's reads only the Result blocks; a block runs burden.l4; and a block
# checks that the two RECORDs of recall-bitemporal.l4 share one transaction stamp.
L4="${1:-l4}"; bless="$2"
cd "$(dirname "$0")" || exit 1
mkdir -p expected
status=0
# Keep the Result blocks and the Ledger blocks; scrub the wall-clock stamp of each RECORD entry.
results() { sed 's/at=[0-9TZ:-]*/at=<time>/' | awk '/^Result:/{f=1;next} /^Ledger/{f=1;print;next} f&&/^$/{f=0;print "--"} f{print}'; }
for f in *.l4; do
  out=$("$L4" run "$f" 2>&1); code=$?
  ok=$(printf '%s\n' "$out" | grep -c 'Code:     eval/assertion-passed')
  bad=$(printf '%s\n' "$out" | grep -c 'Severity: DiagnosticSeverity_Error')
  want=$(sed -n 's/^-- EXPECT-PASSED: //p' "$f"); want=${want:-$(grep -c '^#ASSERT' "$f")}
  expect=$(sed -n 's/^-- EXPECT-EXIT: //p' "$f"); expect=${expect:-0}
  expecterr=$(sed -n 's/^-- EXPECT-ERRORS: //p' "$f"); expecterr=${expecterr:-0}
  verdict=ok
  [ "$code" = "$expect" ] || verdict=FAIL
  [ "$ok" = "$want" ] || verdict=FAIL
  [ "$bad" = "$expecterr" ] || verdict=FAIL
  exp="expected/${f%.l4}.txt"
  if [ "$bless" = "--bless" ]; then printf '%s\n' "$out" | results > "$exp"; fi
  if [ -f "$exp" ]; then
    printf '%s\n' "$out" | results | cmp -s - "$exp" || verdict="FAIL (results differ from $exp)"
  else verdict="FAIL (no $exp; run with --bless and read it)"; fi
  printf '%-22s exit %s  asserts %s/%s  errors %s  %s\n' "$f" "$code" "$ok" "$want" "$bad" "$verdict"
  [ "$verdict" = ok ] || status=1
done
# The L4 file the paper excerpts from the jl4-proleg package: four #ASSERTs, no error, exit 0.
b=../../../jl4-proleg/l4/burden.l4
if [ -f "$b" ]; then
  out=$("$L4" run "$b" 2>&1); code=$?
  ok=$(printf '%s\n' "$out" | grep -c 'Code:     eval/assertion-passed')
  bad=$(printf '%s\n' "$out" | grep -c 'Severity: DiagnosticSeverity_Error')
  verdict=ok
  [ "$code" = 0 ] && [ "$ok" = 4 ] && [ "$bad" = 0 ] || { verdict=FAIL; status=1; }
  printf '%-22s exit %s  asserts %s/4  errors %s  %s\n' "burden.l4 (jl4-proleg)" "$code" "$ok" "$bad" "$verdict"
else
  echo "burden.l4 (jl4-proleg) not found at $b"; status=1
fi
# Two RECORDs of one run share one transaction stamp (the evaluator's clock is read once per
# run; jl4-core/src/L4/Evaluate/Ledger.hs, the note on 'txTime').  The shared stamp is what
# makes EVAL AS OF SYSTEM TIME hide all the entries of a run or none, so check it.
led=$("$L4" run recall-bitemporal.l4 2>&1 | awk '/^Ledger/{f=1;next} f&&/^$/{f=0} f')
rows=$(printf '%s\n' "$led" | grep -c 'source=RECORD')
stamps=$(printf '%s\n' "$led" | sed -n 's/.*at=\([0-9TZ:-]*\).*/\1/p' | sort -u | wc -l | tr -d ' ')
if [ "$rows" = 2 ] && [ "$stamps" = 1 ]; then verdict=ok; else verdict=FAIL; status=1; fi
printf '%-22s ledger rows %s  distinct stamps %s  %s\n' "recall-bitemporal.l4" "$rows" "$stamps" "$verdict"
# printed ranges: lastline must be the last line before the blank line above SCAFFOLD
grep -o 'lstinputlisting\[[^]]*lastline=[0-9]*\]{listings/[a-z-]*\.l4}' ../burden-of-proof.tex 2>/dev/null |
while IFS= read -r m; do
  n=$(printf '%s' "$m" | sed 's/.*lastline=\([0-9]*\).*/\1/'); file=$(printf '%s' "$m" | sed 's/.*listings\/\(.*\)}/\1/')
  mark=$(grep -n '^-- SCAFFOLD' "$file" | cut -d: -f1)
  if [ -z "$mark" ]; then total=$(wc -l < "$file"); [ "$n" -le "$total" ] || { echo "RANGE FAIL $file lastline=$n > $total"; exit 1; }
  elif [ "$n" != "$((mark - 2))" ]; then echo "RANGE FAIL $file: lastline=$n, SCAFFOLD at $mark"; exit 1; fi
done || status=1
exit $status
