#!/usr/bin/env python3
"""Verilator 不报、但综合会出错或者报错的两种写法：
  1. 用强制转换的结果直接当下标，如 pq[2'(i + 2)]：int 转换以后还是有符号的，2、3 变成 -2、-1，综合当成越界取 0，
     而 Verilator 不管符号，仿真看不出来（真的发生过：取指缓冲有一半被综合删掉，所有仿真照样通过）。先放进一个无符号变量再当下标。
  2. 模块一级的信号先使用、后声明。
  python scripts/check_rtl.py"""
import glob, os, re, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); os.chdir(ROOT)
bad = 0
def err(f, n, m):
    global bad; bad += 1; print(f"{f}:{n}: {m}")
for f in sorted(glob.glob("rtl/*/*.sv") + ["fpga/fpga_top.sv"]):
    f = f.replace("\\", "/"); code = [re.sub(r"//.*", "", l) for l in open(f, encoding="utf-8").read().split("\n")]
    for n, l in enumerate(code, 1):
        if re.search(r"[\w\])]\[\s*\w+'\(", l): err(f, n, "强制转换的结果直接当下标，先放进无符号变量")
    decl, start = {}, 0
    for n, l in enumerate(code, 1):
        if re.match(r"\s*module\b", l): decl, start = {}, n
        m = re.match(r"  (?:\(\*.*?\*\)\s*)?(?:logic|wire|reg|int|\w+_t)\b(?:\s+signed)?\s*(?:\[[^\]]*\]\s*)*(\w[^;=]*?)\s*(?:;|=)", l)      # 只看模块一级（缩进两格）的声明
        if m:
            for x in re.split(r",", re.sub(r"\[[^\]]*\]", "", m.group(1))):
                x = x.strip()
                if re.fullmatch(r"[A-Za-z_]\w*", x) and x not in decl: decl[x] = n
        if re.match(r"\s*endmodule\b", l):
            for x, d in decl.items():
                for k in range(start, d - 1):
                    if re.search(r"(?<![\w.'])" + x + r"\b(?!\s*\()", code[k]) and not re.search(r"(?:logic|_t|genvar|int)\b[^;]*\b" + x + r"\b", code[k]): err(f, k + 1, f"{x} 在第 {d} 行才声明"); break
print("RTL 写法检查：" + ("通过" if not bad else f"{bad} 处有问题")); sys.exit(bool(bad))
