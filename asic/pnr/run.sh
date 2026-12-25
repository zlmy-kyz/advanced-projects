#!/bin/bash
# run.sh step : runs pnr/<step>.tcl with the environment set by the caller, log in $RUN/<step>.log
cd /foss/designs/adv3-asic; mkdir -p $RUN; s=$SECONDS; openroad -exit -threads ${THR:-10} pnr/$1.tcl > $RUN/$1.log 2>&1; r=$?
grep -q "invoked from within" $RUN/$1.log && r=1   # a Tcl error leaves openroad -exit with status 0
echo "== $RUN $1 exit $r $((SECONDS-s)) s"; grep -E "^PNR|\[ERROR" $RUN/$1.log; [ $r = 0 ] || tail -12 $RUN/$1.log; exit $r
