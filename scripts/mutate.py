#!/usr/bin/env python3
"""检查测试本身有没有用：往 RTL 里各塞一个错，随机测试必须报出来。抓不到说明测试有盲区。
   python scripts/mutate.py [关键字]     只跑说明里含关键字的。同时跑 4 个，每个约占 1.5 GB 内存，不够就设环境变量 JOBS=2。
   每处默认跑 300 个随机程序（环境变量 N）"""
import os, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
C = "rtl/core/core.sv"; F = "rtl/core/ifu.sv"
M = [  # 说明, 文件, 原文, 改成
 ("前递不区分 E1 里的 load", C, "xl[i]  = w1[i] && e1ld[i];", "xl[i]  = 1'b0;"),
 ("同一级里不排除被后面盖掉的来源", C, "w1[i] = v_e1[i] && e1[i].u.rd_we && !(|(e1[i].dup & v_e1));", "w1[i] = v_e1[i] && e1[i].u.rd_we;"),
 ("级与级之间不排除老的来源", C, "if (k21[j][i] && v_e1[j]) w2g[i] = 1'b0;", ";"),
 ("被没发射的指令盖掉", C, "if (k21[j][i] && v_e1[j]) w2g[i] = 1'b0;", "if (k21[j][i]) w2g[i] = 1'b0;"),
 ("E1 里 load 写的寄存器总从最后一个口取", C, "if (win[i].is_load) lrd1 <= win[i].rd;", ";"),
 ("写缓冲前递选了较老的一项", C, "younger = SBW'(SBW'(l) - h) > SBW'(SBW'(k) - h);", "younger = SBW'(SBW'(l) - h) < SBW'(SBW'(k) - h);"),
 ("不前递 E2 的 store", C, "fe1[y] = &sg[SB_N+1] && stm2[y];", "fe1[y] = 1'b0;"),
 ("E3 的 store 没有盖过写缓冲里更老的", C, "if (!fn2[y] && fa2[y][k]) fsel[y]", "if (fa2[y][k]) fsel[y]"),
 ("同组里分支猜错后不取消后面的指令", C, "v_e2 <= va1 & ~kill1;", "v_e2 <= va1;"),
 ("改道那一拍发射的指令没取消", C, "v_e1 <= rdq ? '0 : issue;", "v_e1 <= issue;"),
 ("改道那一拍 E1 里的错误路径没取消", C, "v_e2 <= va1 & ~kill1;", "v_e2 <= v_e1 & ~kill1;"),
 ("E3 改道那一拍，E3 里的错误路径照样提交", C, "go3[i] = va3[i] && !older", "go3[i] = v_e3[i] && !older"),
 ("E3 改道那一拍，E2 里的错误路径没取消", C, "v_e3 <= rdq3 ? '0 : v_e2;", "v_e3 <= v_e2;"),
 ("同时改道时听了年轻的", C, "for (int i = W-1; i >= 0; i--) if (x3q[i]) rd_pc = p3q[i];", "for (int i = 0; i < W; i++) if (x3q[i]) rd_pc = p3q[i];"),
 ("晚期 ALU 的结果当成 IS 就能拿到", C, "x2[i] = w2[i] && (e2[i].u.is_mul || e2[i].late);", "x2[i] = w2[i] && e2[i].u.is_mul;"),
 ("当拍的逻辑、移位结果当成访存基址能拿到", C, "assign xm[p]  = xw | (xs & {W{ext[p].mem}});", "assign xm[p]  = xw;"),
 ("进 E2 时忘了从 WB 取", C, "if (|e1[i].p2) e2[i].b <= pick(e1[i].p2, wb_d);", ""),
 ("最后一个口照样晚算移位", C, "l = (W == 3 && j == W-1) ? ext[j + k].ls || (s == 1 && ext[j + k].is_store) : s == 0 ?", "l = s == 0 ?"),
 ("改道后没清窗口", C, "win_v <= (rst || rdq) ? '0 : wv_k[kn];", "win_v <= rst ? '0 : wv_k[kn];"),
 ("长指令没回来就允许再写同一个寄存器", C, "ext[p].rs2[2:0] == lgr[t][2:0] || (ext[p].rd_we && ext[p].rd[2:0] == lgr[t][2:0]);", "ext[p].rs2[2:0] == lgr[t][2:0];"),
 ("不等还在 E2 的长指令", C, "bl[i] = |({lvq, ot_b} & tmq[i])", "bl[i] = |({lvq[2], 1'b0, lvq[0], ot_b} & tmq[i])"),
 ("长指令表占满时比错寄存器", C, "lgr[t] = ot_v[t] ? ot_rd[t] : lrq[2];", "lgr[t] = ot_v[t] && !(&ot_v && t == 0) ? ot_rd[t] : lrq[2];"),
 ("load 不等 NICE 访存结束", C, "bm[i] = (win[i].is_load && nice_out) || ", "bm[i] = "),
 ("写缓冲队头漏掉一种旁路", C, "(st3_v && (sb_t_ == sb_h || sb_t_ == sb_h1)) ? st3", "(st3_v && sb_t_ == sb_h) ? st3"),
 ("中断时 mepc 记成下一条", C, "is_x[i].u.exc = 1'b1; is_x[i].u.cause = wcause;", "is_x[i].u.exc = 1'b1; is_x[i].u.cause = wcause; is_x[i].u.pc = win_p[i].pc + 32'd4;"),
 ("取指缓冲出口漏掉一种旁路", F, "q_u[b] <= (at0 || at1) ? uc2[b]", "q_u[b] <= at0 ? uc2[b]"),
 ("返回地址写成 pc+8", "rtl/core/rv_pkg.sv", "? pc_next(p.pc, p.c8) : p.imm", "? pc_next(p.pc, p.c8) + (c.is_jal ? 32'd4 : 32'd0) : p.imm"),
 ("两个口同时写一个寄存器时都记成最后写的", "rtl/core/regfile.sv", "if (we[v] && wa[v] == wa[w]) wl[w] = 1'b0;", ""),
 ("有符号比较的符号位错", "rtl/core/alu.sv", "assign lt = {a[31] ^ ~op.uns,", "assign lt = {a[31],"),
 ("左移少转一位", C, "rr1[i] <= win_p[i].alu.right ? shn[i] : -shn[i];", "rr1[i] <= win_p[i].alu.right ? shn[i] : ~shn[i];"),
 ("错误路径上的 store 没撤销", C, "assign sb_undo = after3(stq3, x3q);", "assign sb_undo = 1'b0;"),
 ("刚入队的 store 不等确认就往外写", C, "assign sbh_gn = !rst && sb_nn != 0 && !sbhn.io && !sb_new;", "assign sbh_gn = !rst && sb_nn != 0 && !sbhn.io;"),
 ("错误路径上的外设读照样发", C, "assign mq_v    = |mmq3 && !after3(mmq3, x3q);", "assign mq_v    = |mmq3;"),
 ("错误路径上的异常照样进", C, "assign trap_q = |kq3 && !after3(kq3, x3q);", "assign trap_q = |kq3;"),
 ("带异常的照样登记长指令", C, "is_x[i].lng  = i == 0 && lgx && !win_p[i].exc;", "is_x[i].lng  = i == 0 && lgx;"),
 ("长指令写回不管最后一个口有没有要写的", C, "assign lwb_wr = lwb_v && !(v_e3[W-1]", "assign lwb_wr = lwb_v && !(1'b0 && v_e3[W-1]"),
 ("除法余数符号错", "rtl/core/div_unit.sv", "nr  <= !f3[0] && a[31];", "nr  <= 1'b0;"),
 ("晚取 load 时不看有效位", C, "(ild2 & v_e2 & {W{sr[i][s].ld}})", "(ild2 & {W{sr[i][s].ld}})"),
 ("基址拿了没对齐的 load 数据", C, "(xl & ({W{!ext[p].mem}} | xh));", "(xl & {W{!ext[p].mem}});"),
 ("1 口第一个操作数拿了没扩展符号的 load 数据", C, "(xl[i] && (ext[p].mem ? xh[i] : xg[i]))", "(xl[i] && ext[p].mem && xh[i])"),
 ("1 口的基址拿了没对齐的 load 数据（真的出过）", C, "(xl[i] && (ext[p].mem ? xh[i] : xg[i]))", "(xl[i] && xg[i])"),
 ("load 的数据直接给了第二个操作数", C, "assign xb[p]  = xa | (xl & {W{!ext[p].m2}});", "assign xb[p]  = xa;"),
 ("算术右移移空的位没填符号位", "rtl/core/alu.sv", "(mf & {32{a[31]}})", "32'd0"),
 ("移位量来自刚发射的指令时不等", C, "|| (win[i].shr && sr[i][1].a1);", ";"),
 ("长指令后面照样同组发射", C, "ext[p-d].is_sys || ext[p-d].lng || ", "ext[p-d].is_sys || "),
 ("猜的目标只核对位置", F, "assign nsame = nrt2 ? nras : njalr2 || &ng;", "assign nsame = nrt2 ? nras : 1'b1;"),
 ("返回指令不核对返回地址", F, "assign nsame = nrt2 ? nras : njalr2 || &ng;", "assign nsame = nrt2 || njalr2 || &ng;"),
 ("取指包跨 256 字节时没截断", F, "|| (x1 && {1'b0, pc1[3:2]} + 3'(i) >= 3'd4)", ""),
 ("pc + 4 没有往高位进位", "rtl/core/decoder.sv", "p.c8 = &e.pc[PKB-1:2];", "p.c8 = 1'b0;"),
 ("写 RAM 时拿了已经写完的队头", C, "assign mo_s  = sb_pop ? sb[sb_h1] : sbh;", "assign mo_s  = sbh;"),
 ("协处理器的写没接上写使能", C, "assign mo_w  = sbh_gn || (nm_vn && !nm_n.rd);", "assign mo_w  = sbh_gn;"),
 ("CSR 立即数指令拿了寄存器的值", C, "assign csr_src = e2[0].u.f3[2] ? {27'd0, e2[0].u.insn[19:15]} : e2[0].r;", "assign csr_src = e2[0].r;"),
 ("基址用错了口", C, "for (int j = 0; j < i; j++) if (win[j].mem) rfb_en[i] = 1'b0;", ""),
 ("刚发射的那组里取了较老的一条", C, "da[3][2] || (da[3][0] && !da[3][1]) : da[2][0] && !da[2][1]", "da[3][2] || da[3][0] : da[2][0]"),
 ("卷积窗口少取一列", "rtl/nice/nice_sobel.sv", "px[r][5] = nxt[r][7:0];", "px[r][5] = cur[r][31:24];"),
]
def one(m):
    d, f, a, b = m
    t = tempfile.mkdtemp(prefix="mut_")
    for x in ("rtl", "sim", "model", "scripts", "tools", "tests", "sw", "fpga"): shutil.copytree(os.path.join(ROOT, x), os.path.join(t, x))
    s = open(os.path.join(t, f), encoding="utf-8").read(); open(os.path.join(t, f), "w", encoding="utf-8").write(s.replace(a, b))
    r = subprocess.run(["bash", "sim/build.sh", "3"], cwd=t, capture_output=True, text=True); assert r.returncode == 0, (d, r.stdout[-500:])
    r = subprocess.run([sys.executable, "scripts/random_test.py", "-n", os.environ.get("N", "300")], cwd=t, capture_output=True, text=True); caught = r.returncode != 0
    shutil.rmtree(t)
    print(f"{'抓到' if caught else '漏掉'}  {d}    {r.stdout.strip().splitlines()[-1].split('；')[0]}", flush=True)
    return caught
for d, f, a, b in M:                                  # 先检查每一处都还找得到，免得改了 RTL 以后白跑
    n = open(os.path.join(ROOT, f), encoding="utf-8").read().count(a); assert n == 1, (d, f, n)
if len(sys.argv) > 1: M = [m for m in M if sys.argv[1] in m[0]]
with ThreadPoolExecutor(int(os.environ.get("JOBS", 4))) as ex: res = list(ex.map(one, M))
print(f"共 {len(M)} 个，抓到 {sum(res)} 个"); sys.exit(not all(res))
