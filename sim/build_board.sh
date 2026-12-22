#!/bin/bash
# 整板仿真（只能在 Linux / WSL 下跑）：sim/build_board.sh [发射宽度]，然后运行 build/board/run.sh，第一行打印虚拟串口的名字
set -eo pipefail
cd "$(dirname "$0")/.."
IW=${1:-3}; D=build/board; mkdir -p $D; rm -f $D/Vfpga_top
RTL="rtl/core/rv_pkg.sv $(ls rtl/core/*.sv | grep -v rv_pkg) $(ls rtl/soc/*.sv rtl/nice/*.sv) fpga/fpga_top.sv sim/xilinx_stub.sv"
verilator --cc --exe --top-module fpga_top -DISSUE_W=$IW -DTCM_INIT +1800-2017ext+sv -O3 --x-assign fast --x-initial fast --noassert -Wno-fatal -Wno-lint -Wno-style -Wno-UNOPTFLAT -Wno-MULTIDRIVEN \
  -GBAUD=6250000 -CFLAGS "-O2 -std=c++17" --Mdir $D $RTL $PWD/sim/tb_board.cpp
make -C $D -f Vfpga_top.mk -j "$(nproc)" > $D/make.log 2>&1 || { grep -iE "error" $D/make.log | head; exit 1; }
cp fpga/init/*.mem $D/; printf '#!/bin/bash\ncd "$(dirname "$0")" && exec ./Vfpga_top\n' > $D/run.sh; chmod +x $D/run.sh
echo "已生成 $D/run.sh"
