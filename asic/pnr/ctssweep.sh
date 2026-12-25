#!/bin/bash
# ctssweep.sh <placed run> <T> <SKEW> <jobs> "ND NF MB" ... : clock tree only, one output dir per setting
cd /foss/designs/adv3-asic; P=$1; export T=$2 SKEW=$3; J=$4; shift 4
one() { d=out/$1_c$2$3$4; mkdir -p $d; cp out/$1/place.odb out/$1/macros.tcl $d/; export RUN=$d THR=3 ND=$2 NF=$3 MB=$4 CS=40 CD=120 BIG=20; bash pnr/run.sh 20_cts | grep -E "exit|arrival|cts|ERROR|groups"; }
export -f one; for n in "$@"; do echo $P $n; done | xargs -P $J -L1 bash -c 'one $0 $1 $2 $3'
