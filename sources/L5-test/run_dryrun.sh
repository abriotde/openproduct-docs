#!/usr/bin/env bash
# L5 test: every importer must run with --dry-run (OPS-F-018, OPS-D-014). Needs network. Never writes the database.
# PASS  = exit 0 and a line "<n>/<m> producers".
# SKIP  = clean exit 1 with "SOURCE UNAVAILABLE" / "SOURCE LIST MISSING" (source gone or input file absent: not a code failure).
# FAIL  = anything else.
cd "$(dirname "$0")/../L6-code" || exit 2
declare -A EXTRA=( [parse_joursdemarche.jl]="--dept 35" [parse_monproducteur.jl]="--dept 35" )
fail=0
for script in parse_*.jl; do
	out=$(timeout 300 julia "$script" --dry-run --limit 3 ${EXTRA[$script]} 2>&1); code=$?
	if [ $code -eq 0 ] && grep -Eq '[0-9]+/[0-9]+ producers' <<<"$out"; then
		echo "PASS $script"
	elif [ $code -eq 1 ] && grep -Eqi 'source (unavailable|list missing)' <<<"$out"; then
		echo "SKIP $script ($(grep -Ei 'source (unavailable|list missing)' <<<"$out" | head -1 | cut -c1-110))"
	else
		echo "FAIL $script (exit $code)"; tail -3 <<<"$out"; fail=1
	fi
done
exit $fail
