#!/bin/bash
# one.sh name T SKEW DIE DENS : synth, hand floorplan, timing estimate
B=/foss/designs/adv3-asic/syn; cd $B/..; bash $B/synth.sh $1 || exit 1
python3 $B/floorplan.py $4 > out/$1/macros.tcl && bash $B/quick.sh $1 $2 $3 $4 $5
