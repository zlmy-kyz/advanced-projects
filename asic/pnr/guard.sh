#!/bin/bash
# guard.sh minMB command... : run a side job at low priority, first in line for the OOM killer, and stop it when the VM gets short of memory
min=$1; shift; echo 1000 > /proc/self/oom_score_adj; nice -n 15 "$@" & p=$!; low=99999
while kill -0 $p 2>/dev/null; do a=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo); [ $a -lt $low ] && low=$a
  if [ $a -lt $min ]; then echo "guard: only $a MB left, stopping the side job"; for c in $(bash "$(dirname "$0")/kids.sh" $p); do kill -9 $c; done; wait $p; exit 9; fi; sleep 2; done
wait $p; r=$?; echo "guard: lowest free memory $low MB"; exit $r
