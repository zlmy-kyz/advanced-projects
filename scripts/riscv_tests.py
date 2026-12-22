#!/usr/bin/env python3
"""编译并运行官方 riscv-tests（rv32ui / um / mi / uzba / uzbb / uzbs，裸机 p 环境）。
每条提交的指令都和参考模型比对，测试程序自己也检查结果。
   python scripts/riscv_tests.py [--w 2|3] [名字…]"""
import argparse, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from build_sw import find_prefix
T = os.path.join(ROOT, "tests", "riscv-tests")
SUITES = ["rv32ui", "rv32um", "rv32mi", "rv32uzba", "rv32uzbb", "rv32uzbs"]
# 不跑的测试和原因
SKIP = {
    "rv32ui/ma_data": "要求硬件支持不对齐访存；这个核按规范允许的方式报异常",
    "rv32mi/breakpoint": "测的是可选的调试触发器（tselect 等 CSR），没有实现",
    "rv32mi/pmpaddr": "测的是可选的物理内存保护（PMP），没有实现",
}

def run(suite, name, w, pfx, out):
    elf = os.path.join(out, f"{suite}-p-{name}.elf")
    r = subprocess.run([pfx + "gcc", "-march=rv32im_zicsr_zifencei_zba_zbb_zbs", "-mabi=ilp32", "-static", "-mcmodel=medany", "-fvisibility=hidden",
                        "-nostdlib", "-nostartfiles", "-I" + T + "/env/p", "-I" + T + "/env", "-I" + T + "/isa/macros/scalar", "-T" + T + "/env/p/link.ld",
                        f"{T}/isa/{suite}/{name}.S", "-o", elf], capture_output=True, text=True)
    if r.returncode: return suite, name, False, "编译失败：" + r.stderr[-400:]
    r = subprocess.run([f"{ROOT}/build/sim_w{w}/Vsoc", elf, "--max", "2000000"], capture_output=True, text=True)
    return suite, name, r.returncode == 0, r.stdout.strip().splitlines()[-8:]

if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("names", nargs="*"); ap.add_argument("--w", type=int, default=3); ap.add_argument("-v", action="store_true")
    a = ap.parse_args(); pfx = find_prefix(); out = os.path.join(ROOT, "build", "riscv-tests"); os.makedirs(out, exist_ok=True)
    jobs = [(s, f[:-2]) for s in SUITES for f in sorted(os.listdir(f"{T}/isa/{s}")) if f.endswith(".S")]
    jobs = [j for j in jobs if (not a.names or j[1] in a.names or j[0] in a.names) and "/".join(j) not in SKIP]
    with ThreadPoolExecutor(os.cpu_count()) as ex: res = list(ex.map(lambda j: run(*j, a.w, pfx, out), jobs))
    bad = [r for r in res if not r[2]]
    for s, n, ok, msg in bad[:4]: print(f"FAIL {s}/{n}"); print("    " + ("\n    ".join(msg) if isinstance(msg, list) else msg))
    if a.v:
        for s, n, ok, msg in res: print("PASS" if ok else "FAIL", f"{s}/{n}", msg[-1] if isinstance(msg, list) and msg else "")
    print(f"riscv-tests（发射宽度 {a.w}）：{len(res) - len(bad)}/{len(res)} 通过；跳过 {len(SKIP)} 个：" + "；".join(f"{k}（{v}）" for k, v in SKIP.items()))
    sys.exit(bool(bad))
