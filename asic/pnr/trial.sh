#!/bin/bash
# trial.sh name netname : placement + clock gate split + timing repair + quick congestion map. Settings from the environment (T SKEW DIE DENS SPAN TD ...)
cd /foss/designs/adv3-asic; export RUN=out/$1 NET=out/$2/net.v; mkdir -p $RUN; [ -f $RUN/macros.tcl ] || python3 syn/floorplan.py $DIE > $RUN/macros.tcl
echo "#### $1 DIE $DIE DENS $DENS TD ${TD:-0}"
bash pnr/run.sh 10_place | grep -E "exit|ERROR"; bash pnr/run.sh 14_regroup | grep -E "exit|ERROR|gates|placed"
# the congestion map needs up to 3 GB: one at a time
DB=place.odb flock /tmp/cong.lock bash pnr/run.sh cong | grep -E "exit|ERROR"
grep -E "GPL-1018|GPL-1002" $RUN/10_place.log; grep "legalized HPWL" $RUN/14_regroup.log | tail -1; grep "^Total  " $RUN/cong.log; python3 pnr/heat.py $RUN/cong.rpt $DIE | head -1; grep "^END" $RUN/14_regroup.log | head -5 | cut -c1-120
