#!/bin/bash
# hold_check.sh db list : extract a routed database without fillers and check hold with on-chip variation (46_ocv), the endpoints that still fail go to $RUN/list
cd /foss/designs/adv3-asic; export ODB=$1 SPEF=pre.spef LIST=$2; T=8.2 bash pnr/run.sh 40_rcx && T=8.656 bash pnr/run.sh 46_ocv
