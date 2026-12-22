#!/usr/bin/env python3
"""检查测试本身有没有用：往 RTL 里各塞一个错，随机测试必须报出来。抓不到说明测试有盲区。"""
import os, re, shutil, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
M = [  # 说明, 文件, 原文, 改成
 ("前递不区分 E1 里的 load", "rtl/core/core.sv", "is_x[i].n1   = is_long(u) || u.is_mul || u.is_load || is_x[i].late;", "is_x[i].n1   = is_long(u) || u.is_mul || is_x[i].late;"),
 ("同一级里选了最老的来源", "rtl/core/core.sv", "s1x[p][s][i] = ma[i] && !(|(ma >> (i + 1))) && !(|mx);", "s1x[p][s][i] = ma[i] && !(|(ma & ((W'(1) << i) - 1'b1))) && !(|mx);"),
 ("写缓冲前递选了较老的一项", "rtl/core/core.sv", "younger = SBW'(SBW'(l) - h) > SBW'(SBW'(k) - h);", "younger = SBW'(SBW'(l) - h) < SBW'(SBW'(k) - h);"),
 ("不前递 E3 的 store", "rtl/core/core.sv", "fs1[y][SB_N] = h2 && stm2[y];", "fs1[y][SB_N] = 1'b0;"),
 ("同组里分支猜错后不取消后面的指令", "rtl/core/core.sv", "v_e2 <= rd3_v ? '0 : v_e1 & ~kill1;", "v_e2 <= rd3_v ? '0 : v_e1;"),
 ("长指令没回来就允许再写同一个寄存器", "rtl/core/core.sv", "ok = win_v[i] && !stop && !sys_fly && !wawq[i];", "ok = win_v[i] && !stop && !sys_fly;"),
 ("返回地址写成 pc+8", "rtl/core/decoder.sv", "u.b_imm = 1; u.imm = e.tgt; u.alt = e.pc + 32'd4;", "u.b_imm = 1; u.imm = e.tgt; u.alt = e.pc + 32'd8;"),
 ("有符号比较的符号位错", "rtl/core/alu.sv", "assign lt = {a[31] ^ ~op.uns,", "assign lt = {a[31],"),
 ("除法余数符号错", "rtl/core/div_unit.sv", "nr  <= !f3[0] && a[31];", "nr  <= 1'b0;"),
 ("load 不等 NICE 访存结束", "rtl/core/core.sv", "if (is_mem(u) && (u_mem || u_long || nice_out)) ok = 1'b0;", "if (is_mem(u) && (u_mem || u_long)) ok = 1'b0;"),
 ("卷积窗口少取一列", "rtl/nice/nice_sobel.sv", "px[r][5] = nxt[r][7:0];", "px[r][5] = cur[r][31:24];"),
 ("中断时 mepc 记成下一条", "rtl/core/core.sv", "to_irq.pc = u.pc;", "to_irq.pc = u.pc + 32'd4;"),
]
missed = []
for i, (d, f, a, b) in enumerate(M):
    t = tempfile.mkdtemp(prefix="mut_")
    for x in ("rtl", "sim", "model", "scripts", "tools", "tests", "sw", "fpga"): shutil.copytree(os.path.join(ROOT, x), os.path.join(t, x))
    s = open(os.path.join(t, f), encoding="utf-8").read(); assert s.count(a) == 1, (d, s.count(a)); open(os.path.join(t, f), "w", encoding="utf-8").write(s.replace(a, b))
    r = subprocess.run(["bash", "sim/build.sh", "3"], cwd=t, capture_output=True, text=True); assert r.returncode == 0, r.stdout[-500:]
    r = subprocess.run([sys.executable, "scripts/random_test.py", "-n", "60"], cwd=t, capture_output=True, text=True); caught = r.returncode != 0
    print(f"{'抓到' if caught else '漏掉'}  {d}    {r.stdout.strip().splitlines()[-1].split('；')[0]}", flush=True)
    if not caught: missed.append(d)
    shutil.rmtree(t)
print(f"共 {len(M)} 个，抓到 {len(M) - len(missed)} 个"); sys.exit(bool(missed))
