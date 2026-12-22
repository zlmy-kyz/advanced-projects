#!/usr/bin/env python3
"""自写 C 测试：RTL 上跑出来的串口输出，和电脑上编译同一份源码的输出逐字节比较。"""
import argparse, os, subprocess, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); sys.path.insert(0, os.path.join(ROOT, "tools"))
import build_sw as b
ap = argparse.ArgumentParser(); ap.add_argument("--w", type=int, default=3); a = ap.parse_args(); pfx = b.find_prefix(); bad = 0
host = os.path.join(ROOT, "build", "ctest_host"); subprocess.run(["gcc", "-O1", "-fwrapv", "-w", "-DHOST", os.path.join(ROOT, "sw/ctest/main.c"), "-o", host], check=True)
ref = subprocess.run([host], capture_output=True).stdout
for opt in (["-O0"], ["-O1"], ["-O2"], ["-O3", "-funroll-loops"], ["-Os"]):
    for march in (b.MARCH, "rv32im_zicsr_zifencei", "rv32i_zicsr_zifencei"):
        tag = "_" + opt[0][1:] + "_" + march.split("_")[0] + ("b" if "zbb" in march else ""); elf = b.build("ctest", pfx, march=march, opt=opt + ["-w", "-fwrapv"], tag=tag)
        out = subprocess.run([f"{ROOT}/build/sim_w{a.w}/Vsoc", elf], capture_output=True).stdout; got = out.split(b"\nPASS")[0].replace(b"\r\n", b"\n"); ok = b"\nPASS" in out and got == ref; bad += not ok
        print(f"  {opt[0]:4s} {march:36s} {'一致' if ok else '不一致'}")
        if not ok: print(got.decode(errors='replace')[-600:])
print(f"自写 C 测试（发射宽度 {a.w}）：{'全部一致' if not bad else '有 %d 个不一致' % bad}，每份输出 {len(ref)} 字节"); sys.exit(bool(bad))
