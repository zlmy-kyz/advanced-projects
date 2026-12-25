#!/bin/bash
# 编译仿真程序：sim/build.sh [发射宽度 2|3] [trace]   输出 build/sim_w<宽度>[_trace]/Vsoc
set -eo pipefail
cd "$(dirname "$0")/.."
IW=${1:-3}; T=${2:-}
D=build/sim_w$IW${T:+_trace}; mkdir -p $D
rm -f $D/Vsoc                                      # 编译失败时绝不能留下旧程序
RTL="rtl/core/rv_pkg.sv $(ls rtl/core/*.sv | grep -v rv_pkg) $(ls rtl/soc/*.sv rtl/nice/*.sv)"
verilator --cc --exe --top-module soc -DISSUE_W=$IW -DSIM_RF0 $VDEFS +1800-2017ext+sv \
  -O3 --x-assign fast --x-initial unique --noassert -Wall -Wno-fatal -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME -Wno-UNOPTFLAT -Wno-IMPORTSTAR -Wno-PINCONNECTEMPTY -Wno-BLKSEQ -Wno-VARHIDDEN \
  -GBAUD=6250000 -GBOOT=${BOOT:-0} ${T:+--trace -CFLAGS -DTRACE} -CFLAGS "-O2 -std=c++17 -DISSUE_W=$IW" --Mdir $D $RTL $PWD/sim/tb.cpp
(cd $D && ls Vsoc_tcm_bank__*.h 2>/dev/null | grep -v Slow | sed 's/.*/#include "&"/' || true) > $D/tcm_banks.h
make -C $D -f Vsoc.mk -j "${J:-6}" > $D/make.log 2>&1 || { grep -E "error|Error" $D/make.log | head -20; exit 1; }
echo "已生成 $D/Vsoc"
