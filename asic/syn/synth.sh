#!/bin/bash
# synth.sh 名字 [目标周期 ps]
cd "$(dirname "$0")/.."; export OUT=out/$1 TNS_PS=${2:-1}; mkdir -p $OUT; s=$SECONDS
/usr/bin/time -f "%M KB" yosys -Q -T -l $OUT/yosys.log -c syn/synth.tcl > /dev/null 2> $OUT/err.txt; r=$?
echo "$1 综合：退出码 $r，$((SECONDS-s)) 秒，$(tail -1 $OUT/err.txt)"; [ $r = 0 ] || { tail -4 $OUT/yosys.log; exit $r; }
grep -E "Chip area|sequential" $OUT/stat.txt; grep -E "Found and reported" $OUT/check.txt; grep -E "RM_IHP|DFFQX1 " $OUT/stat.txt
