#!/bin/bash
# go2.sh name netname T SKEW DIE DENS "steps"
cd /foss/designs/adv3-asic; export RUN=out/$1 T=$3 SKEW=$4 DIE=$5 DENS=$6 NET=out/$2/net.v; mkdir -p $RUN
[ -f $NET ] || bash syn/synth.sh $2 || exit 1; [ -f $RUN/macros.tcl ] || python3 syn/floorplan.py $DIE > $RUN/macros.tcl
for s in $7; do bash pnr/run.sh $s || exit 1; done
