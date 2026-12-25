#!/bin/bash
# 在 WSL 里跑检查：把整个目录同步到 ~/t7/<名字> 再编译、仿真（Windows 盘上太慢）
#   sim/check.sh 名字 [随机程序个数，默认 200，0 = 只跑 CoreMark]
exec < /dev/null; set -o pipefail
A=$(cd "$(dirname "$0")/.." && pwd); N=${1:-t}; RN=${2:-200}; D=~/t7/$N; s=$SECONDS
mkdir -p $D; rsync -a --delete --exclude build --exclude out --exclude .git $A/ $D/ 2>/dev/null || { rm -rf $D; mkdir -p $D; (cd $A && tar cf - --exclude=build --exclude=out --exclude=.git .) | tar xf - -C $D; }
cd $D; mkdir -p build; python3 scripts/check_rtl.py > build/chk.log 2>&1 || { echo "check_rtl 有问题"; tail -5 build/chk.log; }
( python3 tools/build_sw.py > build/sw.log 2>&1 || { echo 软件编译失败; tail -5 build/sw.log; } ) & sim/build.sh 3 > build/b.log 2>&1 || { echo "编译失败"; grep -A6 "%Error\|error:" build/b.log | head -${EL:-24}; exit 1; }; wait
S=build/sim_w3/Vsoc; R=0
ok() { if "${@:2}"; then echo "  通过 $1"; else echo "  失败 $1"; touch build/bad; fi; }; rm -f build/bad
if [ $RN -gt 0 ]; then
  export SEED=${SEED:-$((RANDOM + 1))}; echo "上电随机种子 $SEED"
  ( ok riscv-tests bash -c "python3 scripts/riscv_tests.py > build/rv.log 2>&1"
    ok "C 测试" bash -c "python3 scripts/ctest.py --w 3 > build/ct.log 2>&1"
    for p in hello irq_test; do ok $p bash -c "$S build/sw/$p.elf > build/$p.log 2>&1"; done
    printf 'hello echo\x04' > build/rx1; ok echo bash -c "$S build/sw/echo.elf --rx build/rx1 > build/echo.log 2>&1"
    printf 'TQ' > build/rx2; ok "sobel $($S build/sw/sobel.elf --rx build/rx2 2>&1 | tee build/sobel.log | grep -a 160x100 | head -1 | tr -s ' ' | tr -d '\r')" bash -c "tail -3 build/sobel.log | grep -q PASS" ) &
  ok "随机程序 $RN 个" bash -c "python3 scripts/random_test.py -n $RN --w 3 --seed $((RANDOM * 1000)) > build/rnd.log 2>&1"; wait
fi
$S build/sw/coremark_sim.elf --stat > build/cm.log 2>&1 || { echo "  失败 coremark"; grep -a -B4 '周期.*：' build/cm.log | tail -5; touch build/bad; }
echo "$N：$(grep -a 'CoreMark/MHz' build/cm.log | tr -s ' ' | tr -d '\r')   $(grep -a 'Per iteration' build/cm.log | tr -s ' ' | tr -d '\r')   ($((SECONDS-s)) 秒)"
[ ! -e build/bad ]
