#!/bin/bash
# 开机拷贝 + 串口下载：RAM 里没有下载程序，靠芯片自己从 ROM 拷；再按真实协议下载 hello 并运行。先跑过 check.sh 名字
exec < /dev/null; N=${1:-t}; cd ~/t7/$N || exit 1; A=/mnt/d/EDA/designs/adv3-asic
rm -rf ~/t7/$N.boot; mkdir ~/t7/$N.boot; tar cf - --exclude=build . | tar xf - -C ~/t7/$N.boot; cp -r build/sw ~/t7/$N.boot/build_sw; cd ~/t7/$N.boot; mkdir -p build; mv build_sw build/sw; cp $A/rtl/soc/*.sv rtl/soc/; cp $A/sim/tb.cpp sim/
BOOT=1 sim/build.sh 3 > build/b.log 2>&1 || { tail build/b.log; exit 1; }
python3 - <<'P'
import struct,zlib
d=open('build/sw/hello.bin','rb').read(); B=0x80000000
open('build/rx','wb').write(b'P'+b'L'+struct.pack('<II',B,len(d))+d+struct.pack('<I',zlib.crc32(d))+b'G'+struct.pack('<I',B))
P
BOOTTEST=1 SEED=${SEED:-77} build/sim_w3/Vsoc build/sw/bootloader.elf --boot --rx build/rx --max 700000 > build/boot.log 2>&1
tr -d '\r' < build/boot.log | grep -a -v "^$" | head -12 | cut -c1-150
grep -a -q "sum of squares 0..999 = 332833500" build/boot.log && grep -a -c "BOOT" build/boot.log | sed 's/^/出现 BOOT 提示的次数：/' && echo "开机拷贝和串口下载：通过" || { echo "失败"; tail -5 build/boot.log | cut -c1-200; exit 1; }
