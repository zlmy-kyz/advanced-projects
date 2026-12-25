#!/bin/bash
# from the last routed database to the signed-off layout: fillers, extraction, STA, GDS. FROM = database. Heavy checks (DRC, LVS, fill) follow separately
cd /foss/designs/adv3-asic; cp $RUN/$FROM.drc $RUN/drt.drc
bash pnr/run.sh 36_finish || exit 1
( bash pnr/run.sh 40_rcx && bash pnr/run.sh 41_sta | grep -E "exit|signoff|rror" ) & env -u T bash pnr/50_gds.sh; wait
