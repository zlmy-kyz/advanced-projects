#!/usr/bin/env python3
"""手工排版：python3 syn/floorplan.py 芯片边长um > out/<名字>/macros.tcl
16 块 RAM（1024x32，417 x 336，引脚都在下边）沿四边一圈，引脚朝里：上边 5 块、下边 5 块、左右各 3 块（转 90 度）。
同一个 bank 的 4 块挨着：bank0 上边右 4 块，bank1 下边左 4 块，bank2 左边 3 块加上边最左，bank3 右边 3 块加下边最右。
12 块预测表（256x16，237 x 119）放在左下、右上两个空档，各 2 行 3 列。"""
import sys
D = float(sys.argv[1]); M = 20.2; W, H = 416.64, 336.46; w, h = 236.8, 118.78; CH = float(__import__("os").environ.get("CH", 32)); G = 6.0
def snap(v, p): return round(round(v / p) * p, 3)
out = []
def put(name, x, y, o): out.append("place_macro -macro_name {%s} -location {%.3f %.3f} -orientation %s" % (name, snap(x, 0.42), snap(y, 0.42), o))
ram = lambda b, d: r"u.u_ram.g_bank\[%d\].u.g_d\[%d\].u.g_1024x32.u" % (b, d)
tab = lambda b, t: r"u.u_core.u_ifu.u_tage.g_bank\[%d\].g_tab\[%d\].u_tab.g_256x16.u" % (b, t)
g = (D - 2 * M - 1.0 - 5 * W) / 4; assert g > 4, g
X = [M + i * (W + g) for i in range(5)]; TP = D - M - 3.4; RT = D - M - 0.8; YT = TP - H; YB = M        # TP、RT：核心区的上边、右边（按单元行对齐以后）
for i, (b, d) in enumerate([(2, 3), (0, 0), (0, 1), (0, 2), (0, 3)]): put(ram(b, d), X[i], YT, "R0")
for i, (b, d) in enumerate([(1, 0), (1, 1), (1, 2), (1, 3), (3, 3)]): put(ram(b, d), X[i], YB, "MX")
for k in range(3):
    put(ram(2, 2 - k), M, YT - CH - (k + 1) * W - k * G, "R90")
    put(ram(3, 2 - k), RT - H, YB + H + CH + k * (W + G), "R270")
lo, hi = YB + H + CH, YT - CH - 3 * W - 2 * G                   # 左下空档的上下边
gap = 6.0; top = hi - lo - 2 * h - gap; assert top >= 30, "芯片太小，预测表上方的走线通道只剩 %.1f um" % top      # 两排背靠背，引脚朝外，空隙都留给通道
for j in range(3):
    for r in range(2):
        n = 2 * j + r                                          # 0..5
        x = M + j * (w + 6); y = lo + r * (h + gap)
        put(tab(n % 4, n // 4 if n < 4 else 1), x, y, "R0" if r == 0 else "MX")
        n2 = 6 + n
        put(tab(n2 % 4, n2 // 4), RT - w - j * (w + 6), TP + YB - y - h, "MX" if r == 0 else "R0")
names = [l.split("{")[1].split("}")[0] for l in out]; assert len(set(names)) == 28, len(set(names))
print("\n".join(out))
