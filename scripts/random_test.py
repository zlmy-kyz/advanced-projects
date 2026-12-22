#!/usr/bin/env python3
"""随机程序测试：生成随机汇编，RTL 每提交一条都和参考模型比对，结束后比较整个 RAM。
覆盖：全部整数 / 乘除 / 位操作指令、密集的数据依赖、同地址的 load/store、分支和循环、函数调用、
异常（非法指令、ecall、不对齐）、定时器中断、外设读写、CSR、fence.i 自修改代码、NICE 指令。
   python scripts/random_test.py -n 200 [--w 2|3] [--seed 起始种子]"""
import argparse, os, random, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from build_sw import find_prefix
RR = "add sub sll slt sltu xor srl sra or and mul mulh mulhsu mulhu sh1add sh2add sh3add andn orn xnor min minu max maxu rol ror bset bclr binv bext".split()
RI = "addi slti sltiu xori ori andi".split()
SH = "slli srli srai rori bseti bclri binvi bexti".split()
R1 = "clz ctz cpop sext.b sext.h zext.h orc.b rev8".split()
DV = "div divu rem remu".split()
LD = [("lw", 4), ("lh", 2), ("lhu", 2), ("lb", 1), ("lbu", 1)]
ST = [("sw", 4), ("sh", 2), ("sb", 1)]
FREE = [1] + list(range(4, 28))          # x2 数据基址，x3 外设基址，x28 临时，x29 循环计数，x30/x31 异常处理用

class Gen:
    def __init__(s, seed):
        s.r = random.Random(seed); s.o = []; s.n = 0; s.funcs = []; s.depth = 0
        s.irq = s.r.random() < 0.5; s.hot = s.r.sample(FREE[1:], s.r.choice([3, 5, 9, 24]))
    def L(s): s.n += 1; return f"L{s.n}"
    def reg(s): return f"x{s.r.choice(s.hot) if s.r.random() < 0.85 else s.r.choice(FREE[1:])}"
    def src(s): return "x0" if s.r.random() < 0.04 else s.reg()
    def e(s, t): s.o.append("    " + t)
    def off(s, a):
        x = s.r.randrange(-32, 32) if s.r.random() < 0.7 else s.r.randrange(-1024, 1024)
        return x // a * a
    def simple(s):
        r = s.r; k = r.random()
        if k < 0.30: s.e(f"{r.choice(RR)} {s.reg()}, {s.src()}, {s.src()}")
        elif k < 0.48: s.e(f"{r.choice(RI)} {s.reg()}, {s.src()}, {r.randrange(-2048, 2048) if r.random() < .5 else r.randrange(-4, 5)}")
        elif k < 0.56: s.e(f"{r.choice(SH)} {s.reg()}, {s.src()}, {r.randrange(32)}")
        elif k < 0.61: s.e(f"{r.choice(R1)} {s.reg()}, {s.src()}")
        elif k < 0.64: s.e(f"lui {s.reg()}, {r.randrange(1 << 20)}" if r.random() < .5 else f"auipc {s.reg()}, {r.randrange(1 << 20)}")
        elif k < 0.79: m, a = r.choice(LD); s.e(f"{m} {s.reg()}, {s.off(a)}(x2)")
        elif k < 0.92: m, a = r.choice(ST); s.e(f"{m} {s.src()}, {s.off(a)}(x2)")
        elif k < 0.95: s.e(f"{r.choice(DV)} {s.reg()}, {s.src()}, {s.src()}")
        else: s.e(f"li {s.reg()}, {r.choice([0, 1, -1, 0x7fffffff, -0x80000000, r.randrange(-1 << 31, 1 << 31), r.randrange(256)])}")
    def indirect(s):                      # 用算出来的地址访存
        m, a = s.r.choice(LD + ST); s.e(f"andi x28, {s.reg()}, {0x3fc if s.r.random() < .5 else 0x3c}"); s.e("add x28, x28, x2"); s.e(f"{m} {s.reg()}, {s.r.randrange(0, 4) * 4}(x28)")
    def branch(s):
        l = s.L(); s.e(f"{s.r.choice('beq bne blt bge bltu bgeu'.split())} {s.src()}, {s.src()}, {l}")
        for _ in range(s.r.randrange(0, 5)): s.simple()
        s.o.append(l + ":")
    def loop(s):
        l = s.L(); s.e(f"li x29, {s.r.randrange(2, 12)}"); s.o.append(l + ":")
        for _ in range(s.r.randrange(1, 9)): s.r.choices([s.simple, s.branch, s.indirect], [8, 2, 1])[0]()
        s.e("addi x29, x29, -1"); s.e(f"bnez x29, {l}")
    def call(s):
        f = f"F{s.r.randrange(4)}"; s.funcs.append(f)
        k = s.r.random()
        if k < 0.4: s.e(f"jal x1, {f}")
        elif k < 0.7: s.e(f"call {f}")
        else: s.e(f"la x28, {f}"); s.e("jalr x1, 0(x28)")
    def jump(s):                          # 带返回地址的直接跳转，跳过几条
        l = s.L(); s.e(f"jal {s.reg()}, {l}")
        for _ in range(s.r.randrange(0, 4)): s.simple()
        s.o.append(l + ":"); s.simple()
    def storm(s):                         # 对一两个字密集读写：load 占住端口，多个 store 堆在写缓冲里，考验前递
        w = s.r.randrange(-32, 31) * 4
        for _ in range(s.r.randrange(4, 16)):
            o = w + s.r.choice([0, 0, 0, 4])
            if s.r.random() < 0.5: m, a = s.r.choice(ST); s.e(f"{m} {s.src()}, {o + s.r.randrange(0, 4, a)}(x2)")
            else: m, a = s.r.choice(LD); s.e(f"{m} {s.reg()}, {(o if s.r.random() < .6 else s.r.randrange(-32, 31) * 4) + s.r.randrange(0, 4, a)}(x2)")
            if s.r.random() < 0.2: s.simple()
    def table(s):                         # 间接跳转
        ls = [s.L() for _ in range(4)]; end = s.L(); t = s.L()
        s.e(f"andi x28, {s.reg()}, 3"); s.e(f"la x30, {t}"); s.e("sh2add x28, x28, x30"); s.e("lw x28, 0(x28)"); s.e("jr x28")
        s.o += ["    .align 2", t + ":"] + [f"    .word {x}" for x in ls]
        for x in ls: s.o.append(x + ":"); s.simple(); s.e(f"j {end}")
        s.o.append(end + ":")
    def trap(s):
        k = s.r.randrange(5)
        if k == 0: s.e(".word 0x%08x" % s.r.choice([0xffffffff, 0, 0x02007033 | 0x4 << 25, 0x0000705b, 0x7c1010f3, 0xf1111073]))
        elif k == 1: s.e(s.r.choice(["ecall", "ebreak"]))
        elif k == 2: s.e(f"lw {s.reg()}, {s.r.choice([1, 2, 3])}(x2)")
        elif k == 3: s.e(f"sh {s.reg()}, 1(x2)")
        else: s.e("la x28, trap+2"); s.e(f"jalr {s.reg()}, 0(x28)")
    def csr(s):
        k = s.r.randrange(6)
        if k == 0: s.e(f"csrr {s.reg()}, {s.r.choice(['mcycle', 'minstret', 'mhartid', 'misa', 'mstatus', 'mcause', 'mepc', 'mtval', 'instret', 'mie', 'mhpmcounter3'])}")
        elif k == 1: s.e(f"{s.r.choice(['csrrw', 'csrrs', 'csrrc'])} {s.reg()}, mscratch, {s.src()}")
        elif k == 2: s.e(f"{s.r.choice(['csrrwi', 'csrrsi', 'csrrci'])} {s.reg()}, mscratch, {s.r.randrange(32)}")
        elif k == 3: s.e("fence")
        elif k == 4: s.e("fence.i")
        else: s.e(f"csrw minstret, {s.src()}"); s.simple(); s.e(f"csrr {s.reg()}, minstret")
    def mmio(s):
        k = s.r.randrange(5)
        if k == 0: s.e(f"sw {s.src()}, 0(x3)")
        elif k == 1: s.e(f"lw {s.reg()}, {s.r.choice([0, 4, 8, 12])}(x3)")
        elif k == 2: s.e(f"sw {s.src()}, 0(x3)"); s.e(f"lbu {s.reg()}, 0(x3)")
        elif k == 3: r = s.reg(); s.e(f"lw {r}, 8(x3)"); s.e(f"add {s.reg()}, {r}, {r}")
        else: r = s.reg(); s.e(f"lw {r}, 12(x3)"); s.e(f"lw {r}, 0(x2)")
    def smc(s):                           # 自修改代码
        l = s.L(); rd = s.r.choice(s.hot); s.e(f"li x28, {0x13 | rd << 7 | rd << 15 | s.r.randrange(2048) << 20}"); s.e(f"la x30, {l}"); s.e("sw x28, 0(x30)"); s.e("fence.i"); s.o.append(l + ":"); s.e("nop")
    def nice(s):
        r = s.r; k = r.random()
        I = lambda f7, f3, rd, a, b: s.e(f".insn r 0x0b, {f3}, {f7}, {rd}, {a}, {b}")
        if k < 0.6:
            for _ in range(r.randrange(1, 6)): I(4, 7, s.reg(), s.src(), s.src()); (s.simple() if r.random() < .5 else None)
        elif k < 0.7: I(5, 4, s.reg(), "x0", "x0")
        elif k < 0.75: I(2, 3, "x0", s.reg(), s.reg())
        else:
            w = r.choice([4, 8, 12, 16, 6]); h = r.randrange(1, 7); s.e(f"li x28, {w | h << 16}"); s.e(f"li x30, {r.choice([0, 0, 100, 300])}"); I(0, 3, "x0", "x28", "x30")
            s.e(f"addi x28, x2, {r.choice([-64, 0, 64])}"); s.e(f"addi x30, x2, {r.choice([256, 128, 0])}"); I(1, 3, "x0", "x28", "x30")
            if r.random() < .5: s.e(f"sw {s.reg()}, {s.off(4)}(x2)")
            f = r.randrange(0, h + 1); s.e(f"li x28, {f}"); s.e(f"li x30, {r.randrange(0, h - f + 2)}"); I(3, 7, s.reg(), "x28", "x30")
            for _ in range(r.randrange(0, 6)): (s.simple() if r.random() < .7 else I(4, 7, s.reg(), s.src(), s.src()))
    def program(s, blocks):
        kinds = [s.simple, s.indirect, s.branch, s.loop, s.call, s.table, s.trap, s.csr, s.mmio, s.smc, s.nice, s.jump, s.storm]
        wt = [40, 6, 14, 6, 4, 2, 2, 3, 3, 1, 4, 3, 5]
        for _ in range(blocks): s.r.choices(kinds, wt)[0]()
        body = s.o; s.o = []; r = s.r
        for f in range(4):
            s.o.append(f"F{f}:"); [s.simple() if r.random() < .8 else s.branch() for _ in range(r.randrange(1, 10))]
            s.o = [x for x in s.o if not x.strip().startswith("li x1,")]; s.e("ret")
        fn = s.o
        init = [f"    li x{i}, {r.choice([r.randrange(-1 << 31, 1 << 31), r.randrange(-64, 64)])}" for i in FREE]
        irq = ["    li x30, 0x02004004", "    sw x0, 0(x30)", "    li x30, 0x02004000", f"    li x31, {r.randrange(5, 60)}", "    sw x31, 0(x30)", "    li x30, 0x80", "    csrs mie, x30", "    csrsi mstatus, 8"] if s.irq else []
        return "\n".join([".option norelax", ".globl _start, tohost", ".text", "_start:", "    la x30, trap", "    csrw mtvec, x30", "    la x2, data+1024", "    li x3, 0x10001000"] + init + irq + body +
            ["done:", "    csrci mstatus, 8", "    li x31, 1", "    la x30, tohost", "    sw x31, 0(x30)", "1:  j 1b"] + fn +
            ["    .align 4", "trap:", "    csrr x30, mcause", "    bltz x30, 2f", "    csrr x31, mepc", "    addi x31, x31, 4", "    csrw mepc, x31", "    mret",
             "2:  li x30, 0x0200BFF8", "    lw x31, 0(x30)", f"    addi x31, x31, {r.randrange(3, 40)}", "    li x30, 0x02004000", "    sw x31, 0(x30)", "    mret",
             ".data", "    .align 6", "tohost: .word 0, 0", "    .align 6", "data:"] + ["    .word " + ", ".join(str(r.randrange(1 << 32)) for _ in range(8)) for _ in range(96)]) + "\n"

def one(a):
    seed, w, pfx, out, blocks = a
    g = Gen(seed); base = os.path.join(out, f"r{seed}")
    # x30 在中断里会被改写，所以开中断的程序不能把 x28/x30 用作跨指令的临时值：改用关中断的窗口
    src = g.program(blocks)
    if g.irq: src = protect(src)
    open(base + ".S", "w").write(src)
    r = subprocess.run([pfx + "gcc", "-march=rv32im_zicsr_zifencei_zba_zbb_zbs", "-mabi=ilp32", "-nostdlib", "-static", "-Ttext=0x80000000", "-Tdata=0x80020000", "-Wl,--no-warn-rwx-segments", "-o", base + ".elf", base + ".S"], capture_output=True, text=True)
    if r.returncode: return seed, False, r.stderr[-600:], 0, 0
    r = subprocess.run([f"{ROOT}/build/sim_w{w}/Vsoc", base + ".elf", "--max", "3000000", "-q", "--stat"], capture_output=True, text=True)
    ok = r.returncode == 0; n = cy = 0
    for l in r.stdout.splitlines():
        if "指令 " in l and "周期 " in l: n = int(l.split("指令 ")[1].split()[0]); cy = int(l.split("周期 ")[1].split()[0])
    if ok: os.remove(base + ".S"); os.remove(base + ".elf")
    return seed, ok, "\n".join(r.stdout.strip().splitlines()[-9:]), n, cy

def protect(src):
    """中断处理会改 x30/x31：中断处理程序里把它们存到 mscratch 之外的内存。"""
    src = src.replace("trap:\n    csrr x30, mcause", "trap:\n    sw x30, -1024(x2)\n    sw x31, -1020(x2)\n    csrr x30, mcause")
    return src.replace("    mret", "    lw x30, -1024(x2)\n    lw x31, -1020(x2)\n    mret")

if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("-n", type=int, default=100); ap.add_argument("--w", type=int, default=3); ap.add_argument("--seed", type=int, default=1); ap.add_argument("--blocks", type=int, default=500)
    a = ap.parse_args(); pfx = find_prefix(); out = os.path.join(ROOT, "build", f"random_w{a.w}"); os.makedirs(out, exist_ok=True)
    with ThreadPoolExecutor(os.cpu_count()) as ex: res = list(ex.map(one, [(s, a.w, pfx, out, a.blocks) for s in range(a.seed, a.seed + a.n)]))
    bad = [r for r in res if not r[1]]
    for r in bad[:3]: print(f"FAIL 种子 {r[0]}\n{r[2]}")
    print(f"随机测试（发射宽度 {a.w}）：{len(res) - len(bad)}/{len(res)} 通过，共比对 {sum(r[3] for r in res)} 条指令" + (f"；失败的种子：{[r[0] for r in bad][:20]}" if bad else ""))
    sys.exit(bool(bad))
