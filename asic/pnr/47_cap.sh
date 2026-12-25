#!/bin/bash
# 47_cap.sh 1.1 ... : timing with all extracted capacitances scaled (the fill is not in the extraction, so this shows how much it could matter). T = signoff period
cd /foss/designs/adv3-asic; : "${RUN:?}"; export SKEW=${SKEW:-2.7} T=${T:-8.656} D=0
for k in $*; do sed -E "1,40s/^\*C_UNIT 1(\.0)? PF/*C_UNIT $k PF/" $RUN/chip.spef > $RUN/cap.spef; grep -q "C_UNIT $k PF" $RUN/cap.spef || { echo "C_UNIT not found"; exit 1; }
  echo "capacitance x $k"; SPEF=cap.spef bash pnr/run.sh 46_ocv; cp $RUN/46_ocv.log $RUN/47_cap_$k.log; rm -f $RUN/cap.spef; done
