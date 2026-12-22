#!/usr/bin/env python3
"""不用 Vivado 的可综合性检查和面积估计（pip install yowasp-yosys）。
结果只用来提前发现锁存器、多驱动、没推断成块 RAM 之类的问题；面积和频率以 Vivado 为准。
   python scripts/yosys_check.py [--w 2|3] [--top soc|core] [--flat]     --flat 展平并写出网表，给 est_timing.py 用"""
import argparse, glob, os, re, subprocess, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); os.chdir(ROOT)
ap = argparse.ArgumentParser(); ap.add_argument("--w", type=int, default=3); ap.add_argument("--top", default="soc"); ap.add_argument("--flat", action="store_true"); a = ap.parse_args()
os.makedirs("build/syn", exist_ok=True)
rtl = ["rtl/core/rv_pkg.sv"] + sorted(set(glob.glob("rtl/core/*.sv")) - {"rtl/core/rv_pkg.sv"}) + sorted(glob.glob("rtl/soc/*.sv") + glob.glob("rtl/nice/*.sv"))
rtl = [f.replace("\\", "/") for f in rtl]
ys = f"""read_slang --threads 1 --top {a.top} -DISSUE_W={a.w} {'' if a.flat else '--keep-hierarchy'} {' '.join(rtl)}
check -assert
synth_xilinx -family xc7 -top {a.top} {'-flatten' if a.flat else ''} -noiopad -abc9
tee -o build/syn/stat_{a.top}_w{a.w}.txt stat -hierarchy -tech xilinx
{'write_json build/syn/flat.json' if a.flat else ''}
"""
open("build/syn/run.ys", "w").write(ys)
r = subprocess.run(["yowasp-yosys", "-q", "-l", "build/syn/yosys.log", "build/syn/run.ys"], capture_output=True, text=True)
log = open("build/syn/yosys.log", errors="replace").read()
print("锁存器：", len(re.findall(r"Latch inferred", log)), " 返回码：", r.returncode)
if r.returncode: print(r.stderr[-3000:]); sys.exit(1)
t = open(f"build/syn/stat_{a.top}_w{a.w}.txt").read()
print(t[t.rfind("design hierarchy") - 20:] if not a.flat else t[-1800:])
