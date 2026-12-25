#!/bin/bash
# short local rip-up passes: FROM/DRC = start, then one pass per entry of GROWS. ITER=3 stops before the router switches to "guides tiles" rounds
# (it does that once few violations are left; with widened guides one such round took 2 hours). Every pass is saved, the best one is kept.
cd /foss/designs/adv3-asic; cnt() { grep -c "^violation type" "$RUN/$1"; }
db=$FROM; drc=$DRC; n=$(cnt $drc); i=${START:-2}; echo "$(date +%H:%M) start $db $n" >> $RUN/drfix.txt
for g in $GROWS; do
  [ "$n" = 0 ] && break
  o=loc$i.odb; FROM=$db TO=$o DRC=$drc GROW=$g ITER=${ITER:-3} bash pnr/run.sh 33_local; r=$?; cp $RUN/33_local.log $RUN/33_local_$i.log; unset DETOUR
  [ $r = 0 ] || exit 1
  m=$(cnt $o.drc); echo "$(date +%H:%M) $o $m (grow $g, from $db)" | tee -a $RUN/drfix.txt
  if [ "$m" -le "$n" ]; then db=$o; drc=$o.drc; n=$m; fi
  i=$((i+1))
done
echo "$(date +%H:%M) best: $db $n" | tee -a $RUN/drfix.txt
