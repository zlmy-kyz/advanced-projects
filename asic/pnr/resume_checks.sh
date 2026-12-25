#!/bin/bash
# what was left when the checks were stopped on 2026-12-24 07:10 (computer needed for something else). Run inside the container, about 40 minutes:
#   bash pnr/resume_checks.sh          results: $RUN/drc_parts2.txt, $RUN/ant_m.txt, $RUN/ant_v.txt
# Already clean on chip_fill.gds: metal, mfill, via, top ($RUN/drc_parts.txt). LVS done (pnr/lvs_top.py, $RUN/lvs/top.txt).
# Afterwards: density check (run_drc.py --density_only on chip_fill.gds), 42_ir, netlist simulation with chip.v, README
cd /foss/designs/adv3-asic; export RUN=${RUN:-out/s11_c564}; export GDS=$RUN/chip_fill.gds
Q=$RUN/drcq3 W2=99999 THR=${THR:-3} PARTS="afill pfill active" bash pnr/61_drc_parts.sh 2>&1 | tee $RUN/drc_parts2.txt      # the big ones, one at a time
Q=$RUN/drcq3 PARTS="poly bulk geom extra" bash pnr/61_drc_parts.sh 2>&1 | tee -a $RUN/drc_parts2.txt
for p in m v; do for t in 1 2 3; do PARTS=$p bash pnr/guard.sh 250 bash pnr/62_antenna.sh > $RUN/ant_$p.txt 2>&1; [ $? = 9 ] || break; sleep 60; done; cat $RUN/ant_$p.txt; done
