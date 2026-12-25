#!/bin/bash
cd /foss/designs/adv3-asic; export TOP=mini RUN=out/mini T=9 SKEW=1.0 DIE=420 DENS=0.6 NET=out/mini/net.v OUT=out/mini; mkdir -p $RUN
if [ -z "$1" ]; then bash syn/synth.sh mini || exit 1; fi
echo 'place_macro -macro_name {u_ram.g_256x16.u} -location {90 250} -orientation R0' > $RUN/macros.tcl
for s in ${1:-10_place 20_cts 30_route}; do THR=6 bash pnr/run.sh $s || exit 1; done
