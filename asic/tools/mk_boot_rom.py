#!/usr/bin/env python3
"""把下载程序 build/sw/bootloader.bin 变成 ROM：rtl/soc/boot_rom.sv（python3 tools/build_sw.py bootloader 以后跑）"""
import os, struct
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
d = open(os.path.join(ROOT, "build/sw/bootloader.bin"), "rb").read(); d += bytes(-len(d) % 4); w = struct.unpack("<%dI" % (len(d) // 4), d)
assert len(w) <= 256
s = "// 由 tools/mk_boot_rom.py 生成，不要手改。串口下载程序，%d 个字\nmodule boot_rom (input logic [7:0] a, output logic [31:0] d);\n  localparam int N = %d;\n  always_comb case (a)\n" % (len(w), len(w))
s += "".join("    8'd%d: d = 32'h%08x;\n" % (i, x) for i, x in enumerate(w)) + "    default: d = '0;\n  endcase\nendmodule\n"
open(os.path.join(ROOT, "rtl/soc/boot_rom.sv"), "w", newline="\n", encoding="utf-8").write(s); print("boot_rom.sv：%d 个字" % len(w))
