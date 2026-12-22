#!/usr/bin/env python3
"""编译板上和仿真用的程序。Windows / Linux 都能用。
   python tools/build_sw.py                 编译全部
   python tools/build_sw.py coremark        只编译一个
输出在 build/sw/<名字>.elf / .bin。找不到编译器也没关系，编好的 .bin 在 sw/prebuilt/。"""
import os, shutil, subprocess, sys, glob, argparse
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "build", "sw")
PREFIXES = [os.environ.get("RISCV_PREFIX", ""), "riscv64-unknown-elf-", "riscv-none-elf-", "riscv32-unknown-elf-", "riscv-none-embed-"]

def find_prefix():
    for p in PREFIXES:
        if p and shutil.which(p + "gcc"):
            return p
    sys.exit("没有找到 RISC-V GCC。装好以后放进 PATH，或者设环境变量 RISCV_PREFIX；也可以直接用 sw/prebuilt/ 里编好的 .bin")

MARCH = "rv32im_zicsr_zifencei_zba_zbb_zbs"
BASE = ["-mabi=ilp32", "-mcmodel=medany", "-ffreestanding", "-fno-builtin-printf", "-nostdlib", "-static", "-Wl,--no-warn-rwx-segments", "-Wall", "-Wno-misleading-indentation", "-fno-common"]
COMMON = ["sw/common/start.S", "sw/common/lib.c"]
CM_OPT = ["-O3", "-funroll-all-loops", "-finline-limit=1000", "-mtune=sifive-7-series", "-fno-tree-vrp", "-fgcse-sm", "-fgcse-las",
          "-fipa-pta", "--param=max-inline-insns-auto=200", "--param=max-average-unrolled-insns=200", "-fno-crossjumping", "-fno-tree-sink"]

PROGRAMS = {
    "coremark":     dict(src=sorted(glob.glob(os.path.join(ROOT, "sw/coremark/src/*.c"))) + ["sw/coremark/core_portme.c"],
                         inc=["sw/coremark", "sw/coremark/src"], opt=CM_OPT, defs=["ITERATIONS=0"]),
    "coremark_sim": dict(src=sorted(glob.glob(os.path.join(ROOT, "sw/coremark/src/*.c"))) + ["sw/coremark/core_portme.c"],
                         inc=["sw/coremark", "sw/coremark/src"], opt=CM_OPT, defs=["ITERATIONS=12"]),
}
for d in sorted(glob.glob(os.path.join(ROOT, "sw", "*", "main.c"))):
    n = os.path.basename(os.path.dirname(d))
    PROGRAMS.setdefault(n, dict(src=sorted(glob.glob(os.path.join(os.path.dirname(d), "*.c")) + glob.glob(os.path.join(os.path.dirname(d), "*.S"))), opt=["-Os"] if n == "bootloader" else ["-O2"]))

def build(name, pfx, march=MARCH, opt=None, tag=""):
    """编译一个程序，返回 .elf 的路径"""
    p = PROGRAMS[name]; os.makedirs(OUT, exist_ok=True)
    o = opt if opt is not None else p["opt"]
    boot = name == "bootloader"
    ld = "sw/bootloader/link.ld" if boot else "sw/common/link.ld"
    src = p["src"] if boot else COMMON + p["src"]
    elf = os.path.join(OUT, name + tag + ".elf")
    flags = " ".join(["-march=" + march] + o)
    cmd = [pfx + "gcc", "-march=" + march] + BASE + o + ["-I" + os.path.join(ROOT, i) for i in ["sw/common"] + p.get("inc", [])]
    cmd += ["-D" + d for d in p.get("defs", [])] + ['-DCOMPILER_FLAGS="%s"' % flags]
    cmd += ["-T", os.path.join(ROOT, ld)] + [s if os.path.isabs(s) else os.path.join(ROOT, s) for s in src] + ["-lgcc", "-o", elf]
    subprocess.run(cmd, check=True)
    subprocess.run([pfx + "objcopy", "-O", "binary", elf, elf[:-4] + ".bin"], check=True)
    return elf

if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("names", nargs="*"); ap.add_argument("--install", action="store_true", help="把 .bin 复制到 sw/prebuilt/")
    a = ap.parse_args(); pfx = find_prefix()
    for n in a.names or PROGRAMS:
        e = build(n, pfx); print("%-14s %7d 字节  %s" % (n, os.path.getsize(e[:-4] + ".bin"), os.path.relpath(e, ROOT)))
        if a.install and not n.endswith("_sim"):
            os.makedirs(os.path.join(ROOT, "sw/prebuilt"), exist_ok=True); shutil.copy(e[:-4] + ".bin", os.path.join(ROOT, "sw/prebuilt", n + ".bin"))
