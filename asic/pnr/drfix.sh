#!/bin/bash
# detailed route, then local rip-up passes until the DRC count is 0 or no pass is left. SKIP=1 starts from an existing drt0.odb / drt.drc
# result: $RUN/drfix.txt holds the name of the best database
cd /foss/designs/adv3-asic; cnt() { grep -c "^violation type" "$RUN/$1"; }
[ -n "$SKIP" ] || ITER=16 bash pnr/run.sh 32_droute || exit 1
db=drt0.odb; drc=drt.drc; n=$(cnt $drc); echo "$db $n" | tee $RUN/drfix.txt
i=0
for g in ${GROWS:-12.6 25.2 37.8 12.6 50.4}; do
  [ "$n" = 0 ] && break
  i=$((i+1)); o=loc$i.odb
  FROM=$db TO=$o DRC=$drc GROW=$g ITER=16 bash pnr/run.sh 33_local || exit 1
  cp $RUN/33_local.log $RUN/33_local_$i.log; m=$(cnt $o.drc); echo "$o $m (grow $g)" | tee -a $RUN/drfix.txt
  if [ "$m" -le "$n" ]; then db=$o; drc=$o.drc; n=$m; fi
done
echo "best: $db $n" | tee -a $RUN/drfix.txt
