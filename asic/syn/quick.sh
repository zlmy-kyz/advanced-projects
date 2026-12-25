#!/bin/bash
# quick.sh name T SKEW [DIE] [DENS]
cd "$(dirname "$0")/.."; export OUT=out/$1 T=$2 SKEW=${3:-0}; [ -n "$4" ] && export DIE=$4; [ -n "$5" ] && export DENS=$5; s=$SECONDS; L=$OUT/quick_${2}_${3:-0}.log
openroad -exit -threads 8 syn/quick.tcl > $L 2>&1; r=$?
echo "== $1 T=$2 SKEW=${3:-0} exit $r $((SECONDS-s)) s"; grep QUICK $L; [ $r = 0 ] || tail -8 $L
