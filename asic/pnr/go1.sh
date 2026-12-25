#!/bin/bash
cd /foss/designs/adv3-asic; export RUN=out/p1 T=9 SKEW=2.2 DIE=2320 DENS=0.76 NET=out/e1/net.v; mkdir -p $RUN
[ -f out/e1/net.v ] || bash syn/synth.sh e1; python3 syn/floorplan.py $DIE > $RUN/macros.tcl; bash pnr/run.sh 10_place
