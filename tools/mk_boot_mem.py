#!/usr/bin/env python3
"""把下载程序变成 4 个 bank 的初始化文件 fpga/init/boot_b0..3.mem（放在 RAM 最顶上 4KB）。"""
import os, struct, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
src = os.path.join(ROOT, "build/sw/bootloader.bin")
if not os.path.exists(src): src = os.path.join(ROOT, "sw/prebuilt/bootloader.bin")
d = open(src, "rb").read(); assert len(d) <= 4096 - 512; d += bytes(4096 - len(d))
w = struct.unpack("<1024I", d); os.makedirs(os.path.join(ROOT, "fpga/init"), exist_ok=True)
for b in range(4):
    with open(os.path.join(ROOT, f"fpga/init/boot_b{b}.mem"), "w", newline="\n") as f:
        f.write("@3F00\n" + "\n".join("%08x" % x for x in w[b::4]) + "\n")
print("fpga/init/boot_b0..3.mem 已生成，来自", os.path.relpath(src, ROOT))
