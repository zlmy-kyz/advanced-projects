#!/bin/bash
# run_all.sh name : post-route netlist model ~/t7/gl_<name> runs all programs at once, each from a different random power-up state
cd ~/t7/gl_$1; S=~/t7/s10/build/sw; echo 800 > /proc/self/oom_score_adj; b=$SECONDS
one() { local s=$SECONDS; SEED=$3 timeout 5400 nice -n 5 ./m/Vchip $S/$2.bin $4 > $1.out 2>&1; echo "$1 (seed $3): exit $? $((SECONDS-s)) s, $(tr -d '\r' < $1.out | grep -aoE 'back in the boot program after [0-9]+ cycles|cycle limit' | tail -1)"; }
one hello hello 11 3000000 & one irq irq_test 12 6000000 & one ctest ctest 13 20000000 & one cm coremark_sim 14 60000000 & one hello2 hello 21 3000000 & one irq2 irq_test 22 6000000 & wait
echo "all done in $((SECONDS-b)) s"
