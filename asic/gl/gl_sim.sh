#!/bin/bash
# gl_sim.sh netlist.v outdir : build the netlist model (runs in WSL)
exec < /dev/null; A=/mnt/d/EDA/designs/adv3-asic; N=$1; O=~/t7/gl_$2; s=$SECONDS; rm -rf $O; mkdir -p $O; cd $O; cp $A/$N net.v; cp $A/${3:-$(dirname $N)/cells.v} cells.v
verilator --cc --exe --top-module chip -O3 --x-initial unique --x-assign fast -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -Wno-UNOPTFLAT -CFLAGS "-O1 -std=c++17" --Mdir m net.v cells.v $A/gl/sram_dpi.v $A/gl/tb_gl.cpp > v.log 2>&1 || { grep -A3 "%Error" v.log | head -20; exit 1; }
make -C m -f Vchip.mk -j 8 OPT_FAST=-O1 OPT_SLOW=-O0 > make.log 2>&1 || { grep error make.log | head; exit 1; }; echo "netlist model built in $((SECONDS-s)) s"
