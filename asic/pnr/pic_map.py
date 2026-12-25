#!/usr/bin/env python3
"""pic_map.py run : explaining pictures from the final data: module map with the slowest path, the setup budget of that path, the close-up with the hold cells marked (after pic_gds.py)"""
import json, re, sys, os
import matplotlib; matplotlib.use('Agg'); import matplotlib.pyplot as plt; from matplotlib.patches import Rectangle
R = sys.argv[1]; P = R + '/pic'; INK, SEC, SURF = '#191919', '#666666', '#ffffff'; BLUE, ORANGE, AQUA = '#257de0', '#f47230', '#00b894'
plt.rcParams.update({'font.family': ['DejaVu Sans', 'Droid Sans Fallback'], 'text.color': INK, 'axes.edgecolor': '#cccccc', 'xtick.color': SEC, 'ytick.color': SEC, 'figure.facecolor': SURF})
t = open(R + '/chip.def').read(); u = int(re.search(r'DISTANCE MICRONS (\d+)', t)[1]); C = {}
for m in re.finditer(r'- (\S+) (\S+)[^;]*?(?:PLACED|FIXED) \( (-?\d+) (-?\d+) \) (\S+)', t[t.index('COMPONENTS'):t.index('END COMPONENTS')]):
    if not m[2].startswith(('FILL', 'DECAP', 'WELLTAP', 'ANTENNA')): C[m[1].replace('\\', '')] = (m[2], int(m[3]) / u, int(m[4]) / u, m[5])
lef = open('/foss/pdks/ihp-sg13g2/libs.ref/sg13g2_sram/lef/RM_IHPSG13_1P_1024x32_c2_bm_bist.lef').read()
S = {'1024x32': (416.64, 336.46), '256x16': (236.8, 118.78)}
def size(v): w, h = next(s for k, s in S.items() if k in v[0]); return (h, w) if v[3] in 'WE' else (w, h)
# slowest path from the signoff report
s = open(R + '/41_sta.log').read(); s = s[s.index('Path Type: max'):]; s = s[:s.index('slack')]
path = [(float(m[1]), float(m[2]), m[3], m[4], m[5]) for m in re.finditer(r'([\d.]+)\s+([\d.]+) [v^] (\S+)/(\w+) \((\w+)\)', s) if m[4] != 'A_CLK']
num = lambda k: float(re.search(r'(-?[\d.]+)\s+-?[\d.]+\s+' + k, s)[1]); cap = float(re.findall(r'([\d.]+)\s+[\d.]+\s+clock network delay', s)[1]); launch = path[0][1]
# 1. module map
def group(k):
    if k.startswith('u.u_core.u_ifu'): return 0
    if k.startswith('u.u_core'): return 1
    if k.startswith('u.u_nice'): return 2
    return 3
fl = [[], [], [], []]; other = []
for k, v in C.items():
    if v[0].startswith('DFF'): fl[group(k)].append(v[1:3])
    elif not v[0].startswith('RM_'): other.append(v[1:3])
f, a = plt.subplots(figsize=(12, 12.9), dpi=170); a.set_position([0.03, 0.02, 0.94, 0.873])
a.scatter(*zip(*other), s=0.5, c='#e4e4e4', lw=0, rasterized=True)
for g, c in ((3, '#8a8a8a'), (0, BLUE), (1, ORANGE), (2, AQUA)): a.scatter(*zip(*fl[g]), s=5, c=c, lw=0, rasterized=True)
for k, v in C.items():
    if not v[0].startswith('RM_'): continue
    w, h = size(v); end = k == path[-1][2]; a.add_patch(Rectangle(v[1:3], w, h, fc='#f3f3f3', ec=INK if end else '#9c9c9c', lw=2.4 if end else 1)); q = list(map(int, re.findall(r'\[(\d+)\]', k)))
    a.text(v[1] + w / 2, v[2] + h / 2, (('终点：写使能引脚\n' if end else '') + f'RAM 分组 {q[0]}\n第 {q[1]} 块\n4 KB' if '1024' in v[0] else f'预测表\n组{q[0]} 表{q[1]}'), ha='center', va='center', fontsize=12 if '1024' in v[0] else 9.5, color=INK if end else SEC)
pt = [C[n][1:3] for _, _, n, p, m in path if n in C and not m.startswith('RM_')]; e = C[path[-1][2]]; r = re.search(r'PIN A_WEN\b.*?RECT\s+([\d.]+) ([\d.]+) ([\d.]+) ([\d.]+)', lef, re.S); x, y = (float(r[1]) + float(r[3])) / 2, (float(r[2]) + float(r[4])) / 2
pt.append((e[1] + x, e[2] + (S['1024x32'][1] - y if e[3] == 'FS' else y))); a.plot(*zip(*pt), c=SURF, lw=5, zorder=4); a.plot(*zip(*pt), c=INK, lw=2, zorder=5); a.scatter(*zip(*pt), s=34, c=INK, ec=SURF, lw=1, zorder=6)
box = dict(fc=SURF, ec='#cccccc', boxstyle='round,pad=0.35'); a.annotate('起点：ld1 寄存器', pt[0], (40, 42), textcoords='offset points', fontsize=13, bbox=box, arrowprops=dict(arrowstyle='-', color=INK), zorder=7)
a.add_patch(Rectangle((0, 0), 2360, 2360, fc='none', ec=INK, lw=1.2)); a.set_xlim(-10, 2370); a.set_ylim(-10, 2370); a.set_aspect('equal'); a.axis('off')
f.text(0.035, 0.972, '芯片里各部分放在哪，以及最慢的一条路径', fontsize=22); f.text(0.035, 0.949, '2360 × 2360 µm。彩点是寄存器，按模块着色；浅灰是其余逻辑单元；方框是 SRAM。黑线只表示经过的先后，不是实际走线', fontsize=13, color=SEC)
n = [len(x) for x in fl]
for x, c, l in ((0.035, BLUE, f'取指和分支预测（{n[0]}）'), (0.27, ORANGE, f'译码、执行、寄存器堆（{n[1]}）'), (0.545, AQUA, f'协处理器（{n[2]}）'), (0.72, '#8a8a8a', f'其他（{n[3]}）'), (0.84, INK, '最慢路径')):
    f.patches.append(Rectangle((x, 0.912), 0.013, 0.012, transform=f.transFigure, fc=c)); f.text(x + 0.018, 0.9135, l, fontsize=12.5)
f.savefig(P + '/map.png'); plt.close(f)
# 2. setup budget at the signoff period
arr = path[-1][1]; unc = -num('clock uncertainty'); su = -num('library setup time'); crp = num('clock reconvergence pessimism'); req = 8.2 + cap + crp - unc - su; T = 8.2 + arr - req
buf = sum(d for d, _, _, p, m in path[1:-1] if m.startswith('BUF')) + path[-1][0]; reg = path[1][0]; gate = arr - launch - buf - reg; print(f'arrival {arr} required at 8.2 {req:.3f} T {T:.3f} reg {reg} gates {gate:.3f} buffers {buf:.3f}', len(path))
f, a = plt.subplots(figsize=(13, 5.6), dpi=170); a.set_position([0.105, 0.13, 0.88, 0.66]); gap = 0.022
def bar(y, parts):
    x = 0
    for w, c, l, tc in parts: a.add_patch(Rectangle((x + gap / 2, y), w - gap, 0.5, fc=c, lw=0)); a.text(x + w / 2, y + 0.25, l, ha='center', va='center', color=tc, fontsize=12.5 if w > 1 else 10.5); x += w
G = '#dcdcdc'
bar(1.0, [(launch, G, f'时钟走到寄存器\n{launch:.2f} ns', INK), (reg, '#0f4a96', f'寄存器\n{reg:.2f}', SURF), (gate, '#1b64be', f'逻辑门\n{gate:.2f} ns', SURF), (buf, '#519ced', f'驱动长线的\n缓冲器 {buf:.2f}', INK)])
bar(0.0, [(T, G, f'一个时钟周期\n{T:.2f} ns = 115.5 MHz', INK), (cap + crp - unc - su, '#f3f3f3', f'能用的\n{cap + crp - unc - su:.2f} ns', INK), (su, ORANGE, '', INK), (unc, '#f9b48f', '', INK)])
e = T + cap + crp; a.text(e + 0.1, 0.36, f'深橙：SRAM setup {su:.2f}', va='center', fontsize=12); a.text(e + 0.1, 0.14, f'浅橙：时钟不确定度 {unc:.2f}', va='center', fontsize=12)
a.plot([T + gap, T + gap, e, e], [-0.05, -0.12, -0.12, -0.05], c=SEC, lw=1.4); a.text((T + e) / 2, -0.17, f'SRAM 时钟到达 {cap + crp:.2f} ns', ha='center', va='top', fontsize=12)
a.plot([arr, arr], [0, 1.62], c=INK, lw=2); a.text(arr, 1.67, f'{arr:.2f} ns：数据刚好赶上，余量 0', ha='right', fontsize=13)
a.set_xlim(0, 13.4); a.set_ylim(-0.45, 1.9); a.set_yticks([0.25, 1.25]); a.set_yticklabels(['最晚允许', '数据到达'], fontsize=14, color=INK); a.set_xticks(range(0, 13, 2)); a.set_xlabel('从时钟沿算起（ns）', fontsize=12, color=SEC); a.tick_params(length=0)
for k in ('top', 'right', 'left'): a.spines[k].set_visible(False)
f.text(0.03, 0.92, '建立时间（setup）为什么卡在 115.5 MHz', fontsize=21); f.text(0.03, 0.85, '最慢路径：ld1 寄存器 → RAM 写使能。慢角 1.08 V / 125 °C，签核 STA 的数据；同类单元的延时合并成一段', fontsize=12.5, color=SEC); f.savefig(P + '/setup.png'); plt.close(f)
# 3. close-up with the hold cells marked
X, Y, W = map(float, sys.argv[2].split(':')); im = plt.imread(P + '/close.png'); f = plt.figure(figsize=(12, 12.8), dpi=170); a = f.add_axes([0.02, 0.01, 0.96, 0.9]); a.imshow(im, extent=[X, X + W, Y, Y + W]); n = 0
for k, v in C.items():
    if k.startswith('hold_') and X - 3 < v[1] < X + W and Y - 3.4 < v[2] < Y + W: a.add_patch(Rectangle(v[1:3], (7 if v[0].startswith('DLY') else 4) * 0.42, 3.36, fc='none', ec=SURF, lw=2.6)); n += 1
a.plot([X + W - 6.5, X + W - 1.5], [Y + 0.9] * 2, c=SURF, lw=5); a.text(X + W - 4, Y + 1.2, '5 µm', color=SURF, ha='center', fontsize=15); a.set_xlim(X, X + W); a.set_ylim(Y, Y + W); a.axis('off')
f.text(0.025, 0.96, f'放大约 80 倍：{W:.0f} × {W:.0f} µm 的一小块', fontsize=21); f.text(0.025, 0.932, f'白框是这次为保持时间新加的延时单元（画面里 {n} 个，含边上只露一部分的）。红褐色竖条是晶体管的栅，横向蓝条是电源轨，绿色块是有源区，其余是走线', fontsize=11.5, color=SEC); f.savefig(P + '/closeup.png')
