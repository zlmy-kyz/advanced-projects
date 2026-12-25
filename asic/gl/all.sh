#!/bin/bash
# all.sh run name : netlist simulation from start to end (in WSL): build the model of out/<run>/chip.v, run every program at once, judge
A=/mnt/d/EDA/designs/adv3-asic/gl; bash $A/gl_sim.sh out/$1/chip.v $2 || exit 1
bash $A/run_all.sh $2 & bash $A/run_sobel.sh $2 > /dev/null & wait; bash $A/check.sh $2
