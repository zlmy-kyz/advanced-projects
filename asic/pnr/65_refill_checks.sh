#!/bin/bash
# after 56_actfill.sh only layers 1/22 and 5/22 differ (fill_diff.py proves it), so only the decks that read Activ:filler or GatPoly:filler have to run again on the new layout.
# geom (offgrid, angle) is left out because the extra part contains all of its rules. Result: $RUN/refill.txt, every line must say clean
cd /foss/designs/adv3-asic; export RUN=${RUN:-out/s11_c564}; export GDS=${GDS:-$RUN/chip_fill2.gds}; D=/foss/pdks/ihp-sg13g2/libs.tech/klayout/tech/drc/rule_decks; O=$RUN/refill.txt
r=$(grep -lE "activ_filler|gatpoly_filler|\((1|5), *22\)|\"(1|5)/22" -r $D --include=*.drc | sed 's/.*\///' | sort | paste -sd' '); w="3_1_offgrid.drc 3_2_angle.drc 5_5_activ.drc 5_6_activfiller.drc 5_8_gatpoly.drc 5_9_gatpolyfiller.drc density.drc layers_def.drc sg13g2_maximal.drc"
[ "$r" = "$w" ] || { echo "the list of decks that read these layers is not as expected: $r"; exit 1; }
echo "$(date +%H:%M) $GDS $(md5sum < $GDS | cut -c1-32)" | tee $O; rm -rf $RUN/drcq4
( for t in 1 2 3; do bash pnr/guard.sh 300 bash pnr/63_density.sh > $RUN/dens.txt 2>&1; [ $? = 9 ] || break; sleep 60; done; echo "$(date +%H:%M) $(grep density $RUN/dens.txt)" | tee -a $O ) &
sleep 30; Q=$RUN/drcq4 PARTS="afill pfill active poly extra" bash pnr/61_drc_parts.sh 2>&1 | tee -a $O; wait; echo "$(date +%H:%M) finished" | tee -a $O
