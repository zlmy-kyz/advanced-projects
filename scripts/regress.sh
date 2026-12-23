#!/bin/bash
# 全部回归：RTL 写法检查，然后两种发射宽度 × （riscv-tests、随机程序、自写 C 测试、板上程序、CoreMark）
#   scripts/regress.sh [随机程序个数，默认 300]
set -eo pipefail
cd "$(dirname "$0")/.."
N=${1:-300}
python3 scripts/check_rtl.py                 # Verilator 不报、综合会出错的写法
python3 tools/build_sw.py > /dev/null
printf 'hello echo\x04' > build/rx_echo.bin; printf 'TQ' > build/rx_sobel.bin
for w in 3 2; do
  sim/build.sh $w 2>&1 | grep -E "rror|已生成"
  S=build/sim_w$w/Vsoc
  python3 scripts/riscv_tests.py --w $w
  python3 scripts/random_test.py -n $N --w $w --seed $((RANDOM * 1000))
  python3 scripts/ctest.py --w $w | tail -1
  for p in hello irq_test; do $S build/sw/$p.elf > build/$p.log && echo "$p：PASS" || { tail -20 build/$p.log; exit 1; }; done
  $S build/sw/echo.elf --rx build/rx_echo.bin > build/echo.log && echo "echo：PASS" || { tail -20 build/echo.log; exit 1; }
  $S build/sw/sobel.elf --rx build/rx_sobel.bin > build/sobel.log && echo "sobel：PASS  $(grep -a '320x240' build/sobel.log | head -1 | tr -s ' ' | tr -d '\r')" || { tail -20 build/sobel.log; exit 1; }
  $S build/sw/coremark_sim.elf > build/coremark_w$w.log && echo "coremark：$(grep -a 'CoreMark/MHz' build/coremark_w$w.log | tr -s ' ' | tr -d '\r')" || { tail -20 build/coremark_w$w.log; exit 1; }
done
echo "全部通过"
