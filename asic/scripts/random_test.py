#!/usr/bin/env python3
"""随机程序测试：生成随机汇编，RTL 每提交一条都和参考模型比对，结束后比较整个 RAM。
覆盖：全部整数 / 乘除 / 位操作指令、密集的数据依赖、同地址的 load/store、分支和循环、函数调用、
异常（各种非法编码、ecall、不对齐）、定时器中断、外设读写、CSR、fence.i 自修改代码、NICE 指令、长指令表占满、刚算出来的结果当访存基址、
长指令写回时借用写口的同时晚取 load 的数据、改写跳转指令的目标、前递规则的各种组合、字节和半字 load 的结果当访存基址。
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
    def base(s):                          # 刚算出来的结果（乘法、晚期 ALU、load、移位）马上当访存基址
        r = s.r; k = r.randrange(5)
        if k == 4:                        # 字节、半字的 load 结果当基址：地址不在 RAM 里，读出来是 0，但是地址要算对
            m, a = r.choice(LD[1:]); s.e(f"{m} x28, {s.off(a)}(x2)")
            if r.random() < .3: s.simple()
            m, a = r.choice(LD); s.e(f"{m} {s.reg()}, {r.randrange(-8, 8) * 4}(x28)"); return
        if k == 0: s.e("li x28, 1"); s.e("mul x28, x2, x28")
        elif k == 1: s.e(f"lw x28, {s.off(4)}(x2)"); s.e("andi x28, x28, 0x7c"); s.e("add x28, x28, x2")
        elif k == 2: s.e(f"sw x2, 1020(x2)"); s.e("lw x28, 1020(x2)")
        else: s.e("srli x28, x2, 4"); s.e("slli x28, x28, 4")
        for _ in range(r.choice([0, 0, 1, 1, 2, 3, 4])): s.simple()
        m, a = r.choice(LD + ST); s.e(f"{m} {s.reg()}, {r.randrange(-8, 8) * 4}(x28)")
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
    def illegal(s):                       # 各种没有的编码，寄存器号都是有用的：译码把它们随便归了类（除法、跳转、load……），必须报异常而且什么都不改
        r = s.r; d, a, b = (r.choice(FREE[1:]) for _ in range(3)); k = r.randrange(8)
        w = lambda op, f3, f7=None: (r.randrange(128) if f7 is None else f7) << 25 | b << 20 | a << 15 | f3 << 12 | d << 7 | op
        ok = {0: range(8), 1: range(8), 0x20: (0, 4, 5, 6, 7), 0x10: (2, 4, 6), 5: (4, 5, 6, 7), 0x14: (1,), 0x34: (1,), 0x24: (1, 5), 0x30: (1, 5), 4: (4,)}
        if k < 3: f = r.choice([3, 9, 0x11, 0x21, 0x41, 7, 0x25, 2, 0x40, r.randrange(128)]); f3 = r.randrange(8); return w(0x33, f3, f) if f3 not in ok.get(f, ()) else w(0x33, 1, 0x20)
        if k == 3: return w(0x13, r.choice([1, 5]), r.choice([1, 3, 0x41, 0x08, 0x7f]))
        if k == 4: return r.choice([w(0x03, r.choice([3, 6, 7])), w(0x23, r.choice([3, 4, 5, 6, 7]))])
        if k == 5: return r.choice([w(0x63, r.choice([2, 3])), w(0x67, r.choice([1, 2, 5, 7]))])
        if k == 6: return w(r.choice([0x07, 0x27, 0x2f, 0x43, 0x53, 0x57, 0x3b, 0x1b, 0x7b, 0x5b]), r.randrange(8))
        return w(r.choice([0x33, 0x63, 0x6f, 0x03, 0x0b, 0x13]), r.randrange(8)) & ~3 | r.randrange(3)
    def trap(s):
        k = s.r.randrange(9)
        if k > 4: s.e("nop") if s.r.random() < .3 else None; s.e(".word 0x%08x" % s.illegal()); return s.simple()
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
    def pair(s):                          # 前递规则：每种产生结果的指令 × 每种用法 × 隔几条。提频时限制了一些组合不能直接拿，逐个组合都要走到
        r = s.r; d = r.choice(FREE[1:]); oth = [x for x in FREE[1:] if x != d]; o = lambda: f"x{r.choice(oth)}"
        keep = r.random() < .5            # d 里要是一个能用的地址（当基址、跳转目标），所以产生它的指令只能是"值不变"的那几种
        if keep:
            l = s.L(); jump = r.random() < .3
            s.e(f"la x28, {l}" if jump else f"addi x28, x2, {r.randrange(-16, 16) * 4}"); s.e("li x30, 1")
            for _ in range(r.randrange(0, 4)): s.e(f"{r.choice(RI)} {o()}, {o()}, {r.randrange(-64, 64)}")
            a = s.off(4)
            P = [["add {d}, x28, x0"], ["or {d}, x0, x28"], ["and {d}, x28, x28"], ["andn {d}, x28, x0"], ["slli {d}, x28, 0"], ["sh2add {d}, x0, x28"], ["maxu {d}, x28, x0"], ["mul {d}, x28, x30"], ["rori {d}, x28, 0"],
                 ["bclri x28, x28, 0", "add {d}, x28, x0"], [f"sw x28, {a}(x2)", f"lw {{d}}, {a}(x2)"], [f"lw x30, {a}(x2)", "and x30, x30, x0", "add {d}, x28, x30"], ["divu {d}, x28, x30"], ["csrw mscratch, x28", "csrr {d}, mscratch"]]
        else:
            P = [[f"{r.choice(RR)} {{d}}, {o()}, {o()}"], [f"{r.choice(RI)} {{d}}, {o()}, {r.randrange(-2048, 2048)}"], [f"{r.choice(SH)} {{d}}, {o()}, {r.randrange(32)}"], [f"{r.choice(R1)} {{d}}, {o()}"], [f"lui {{d}}, {r.randrange(1 << 20)}"],
                 [f"{r.choice(DV)} {{d}}, {o()}, {o()}"], ["lw {d}, 4(x3)"], [f".insn r 0x0b, 7, 4, {{d}}, {o()}, {o()}"]] + [[f"{m} {{d}}, {s.off(k)}(x2)"] for m, k in LD] + [[f"lw x30, {s.off(4)}(x2)", f"{r.choice(RR)} {{d}}, x30, {o()}"]]
        for _ in range(r.randrange(0, 3)): s.e("addi x0, x0, 0")                 # 换一个发射口
        for x in r.choice(P): s.e(x.format(d=f"x{d}"))
        for _ in range(r.choice([0, 0, 0, 1, 1, 2, 2, 3, 4, 5, 6])):              # 中间隔几条不相干的
            k = r.random()
            if k < .6: s.e(f"{r.choice(RI + SH[:3])} {o()}, {o()}, {r.randrange(32)}")
            elif k < .8: m, a = r.choice(LD); s.e(f"{m} {o()}, {s.off(a)}(x2)")
            elif k < .9: s.e(f"{r.choice(RR)} {o()}, {o()}, {o()}")
            else: m, a = r.choice(ST); s.e(f"{m} {o()}, {s.off(a)}(x2)")
        d = f"x{d}"
        if keep and jump:
            s.e(f"jalr {r.choice(['x0', o()])}, 0({d})")
            for _ in range(r.randrange(0, 3)): s.simple()
            s.o.append(l + ":")
        elif keep: m, a = r.choice(LD + ST); s.e(f"{m} {o()}, {r.randrange(-8, 8) * 4}({d})")
        else:
            k = r.randrange(11)
            if k == 0: s.e(f"{r.choice(RR)} {o()}, {d}, {o()}")
            elif k == 1: s.e(f"{r.choice(RR)} {o()}, {o()}, {d}")
            elif k == 2: s.e(f"{r.choice(['sll', 'srl', 'sra', 'rol', 'ror', 'bset', 'bext'])} {o()}, {o()}, {d}")
            elif k == 3: s.e(f"{r.choice(['mul', 'mulh', 'mulhu', 'mulhsu'])} {o()}, " + r.choice([f"{d}, {o()}", f"{o()}, {d}", f"{d}, {d}"]))
            elif k == 4: x = s.L(); s.e(f"{r.choice('beq bne blt bge bltu bgeu'.split())} " + r.choice([f"{d}, {o()}", f"{o()}, {d}"]) + f", {x}"); s.simple(); s.simple(); s.o.append(x + ":")
            elif k == 5: m, a = r.choice(ST); s.e(f"{m} {d}, {s.off(a)}(x2)")
            elif k == 6: s.e(f"{r.choice(RI + SH)} {o()}, {d}, {r.randrange(32)}")
            elif k == 7: s.e(f"{r.choice(R1)} {o()}, {d}")
            elif k == 8: s.e(f"{r.choice(DV)} {o()}, " + r.choice([f"{d}, {o()}", f"{o()}, {d}"]))
            elif k == 9: s.e(f"csrw mscratch, {d}"); s.e(f"csrr {o()}, mscratch")
            else: m, a = r.choice([("lb", 1), ("lbu", 1), ("sb", 1)] + LD[1:3]); s.e(f"andi x28, {d}, 0x7f"); s.e(f"{m} {o()}, {r.randrange(0, 4) * 4}({r.choice(['x28', 'x28', d if m[0] == 'l' else 'x28'])})")
    def retarget(s):                      # 把一条跳转改成跳到别处再执行：下一地址预测器里还是旧目标，必须核对出来
        r = s.r; p = s.L(); end = s.L(); s.e(f"la x30, {p}")
        for t in r.sample([1, 2, 3, 4], 2):
            l = s.L(); s.e(f"li x28, {(4 * t & 0x7fe) << 20 | 0x6f if r.random() < .6 else (4 * t & 0x1e) << 7 | 0x63}")         # jal x0 / beq x0, x0，跳过 t - 1 条
            s.e("sw x28, 0(x30)"); s.e("fence.i"); s.e(f"li x29, {r.randrange(1, 5)}"); s.o.append(l + ":"); s.e(f"jal x1, {p}"); s.e("addi x29, x29, -1"); s.e(f"bnez x29, {l}")
        s.e(f"j {end}"); s.o.append(p + ":"); s.e("nop")
        for _ in range(4): s.e(f"addi {s.reg()}, {s.reg()}, {r.randrange(1, 100)}")
        s.e("ret"); s.o.append(end + ":")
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
    def full(s):                          # 慢的除法占住长指令表第 0 项，再把表塞满（4 项），然后马上乱序读、改写它们的结果
        r = s.r; ds = r.sample(FREE[1:], 4)
        for i, d in enumerate(ds):
            if i == 0 or r.random() < .2: s.e(f"{r.choice(DV)} x{d}, {s.src()}, {s.src()}")
            else: s.e(f".insn r 0x0b, 7, 4, x{d}, {s.src()}, {s.src()}")
        if r.random() < .5: r.shuffle(ds)
        for d in ds:
            k = r.random()
            if k < .35: s.e(f"{r.choice(RR)} {s.reg()}, x{d}, {s.src()}")
            elif k < .5: s.e(f"addi x{d}, x0, {r.randrange(100)}")
            elif k < .8: s.e(f"sw x{d}, {s.off(4)}(x2)")                 # store 和分支不写寄存器，等结果的时候不会碰巧被别的条件挡住
            else: l = s.L(); s.e(f"beq x{d}, {s.src()}, {l}"); s.simple(); s.o.append(l + ":")
    def borrow(s):                        # 长指令的结果陆续写回（借用最后一个写口），同时一串连着的 load，结果马上当第二个操作数、移位量或 store 的数据
        r = s.r; rs = r.sample(FREE[1:], 9); ds, ls = rs[:4], rs[4:]
        for n in range(r.randrange(5, 13)):
            if n == 0 or r.random() < .4: s.e(f".insn r 0x0b, 7, 4, x{r.choice(ds)}, {s.src()}, {s.src()}" if r.random() < .7 else f"{r.choice(DV)} x{r.choice(ds)}, {s.src()}, {s.src()}")
            a = r.choice(ls)
            for d in [a] + [r.choice([x for x in ls if x != a]) for _ in range(r.choice([0, 1, 1, 2]))]: m, k = r.choice(LD); s.e(f"{m} x{d}, {s.off(k)}(x2)")
            if r.random() < .3: s.e(f"{r.choice(RI)} {s.reg()}, {s.src()}, {r.randrange(-64, 64)}")
            k = r.random()
            if k < .4: m, q = r.choice(ST); s.e(f"{m} x{a}, {s.off(q)}(x2)")
            elif k < .9: s.e(f"{r.choice(RR)} {s.reg()}, {s.src()}, x{a}")
            else: s.branch()
    def program(s, blocks):
        kinds = [s.simple, s.indirect, s.branch, s.loop, s.call, s.table, s.trap, s.csr, s.mmio, s.smc, s.nice, s.jump, s.storm, s.full, s.base, s.borrow, s.retarget, s.pair]
        wt = [40, 6, 14, 6, 4, 2, 4, 3, 3, 1, 4, 3, 5, 3, 7, 4, 2, 16]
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
    if seed % 2: src = src.replace("\n.data\n", "\n")     # 数据紧跟在代码后面，在同一块 SRAM 里：取指和读写数据会撞
    open(base + ".S", "w").write(src)
    r = subprocess.run([pfx + "gcc", "-march=rv32im_zicsr_zifencei_zba_zbb_zbs", "-mabi=ilp32", "-nostdlib", "-static", "-Ttext=0x80000000", "-Tdata=0x80008000", "-Wl,--no-warn-rwx-segments", "-o", base + ".elf", base + ".S"], capture_output=True, text=True)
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
