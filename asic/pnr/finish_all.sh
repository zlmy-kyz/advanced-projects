#!/bin/bash
# finish_all.sh db : routed database -> signoff, GDS, fill, and next to it the checks that only need the database. OLD = filled layout with the same top metals (57_fill.sh)
cd /foss/designs/adv3-asic; : "${RUN:?}" "${OLD:?}"; export SKEW=${SKEW:-2.7}; s=$SECONDS
FROM=$1 T=8.2 bash pnr/final.sh; grep -E "^PNR" $RUN/36_finish.log
[ "$(grep -hE "antenna violations: 0$|DRC violations: 0$" $RUN/36_finish.log | wc -l)" = 2 ] || { echo "not clean, stop"; exit 1; }
grep -q "slew/cap/fanout violations: 0 / 0 / 0" $RUN/41_sta.log || { echo "limits violated, stop"; exit 1; }
( bash pnr/57_fill.sh > $RUN/fill_run.txt 2>&1; grep -E "density|difference|IDENT|DIFF|total|missing|rror" $RUN/fill_run.txt ) &
( LIST=hold5_final.txt T=8.656 bash pnr/run.sh 46_ocv; T=8.656 bash pnr/run.sh 44_checks; T=8.656 bash pnr/run.sh 42_ir; grep -E "Worstcase|Percentage" $RUN/42_ir.log ) & wait; echo "finish_all $((SECONDS-s)) s, $(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo) MB free"
