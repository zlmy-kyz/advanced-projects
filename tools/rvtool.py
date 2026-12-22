#!/usr/bin/env python3
"""电脑端工具：下载程序、看串口输出、Sobel 演示、一次跑完全部板上测试。
需要：pip install pyserial   （Sobel 演示还要 pip install pillow）

  python tools/rvtool.py ports                              列出串口
  python tools/rvtool.py -p COM5 ping                       检查板子在不在（板子停在下载程序里时有效）
  python tools/rvtool.py -p COM5 run sw/prebuilt/hello.bin   下载并运行，显示输出（Ctrl+C 退出）
  python tools/rvtool.py -p COM5 sobel 图片.png [--thr 150]   把图发给板子，显示并保存 原图 | 软件结果 | 硬件结果
  python tools/rvtool.py -p COM5 all                        跑完全部测试，结果写进 results/board_report.md

板子没反应时：按一下 BTN0（复位），LED 开始跑马灯就是在等下载。"""
import argparse, json, os, struct, sys, time, zlib
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = 0x80000000
try: import serial
except ImportError: sys.exit("缺少 pyserial：pip install pyserial")

class Board:
    def __init__(s, port, baud): s.s = serial.Serial(port, baud, timeout=0.2); s.baud = baud
    def read(s, n, timeout):
        """正好读 n 个字节，超时报错"""
        b = b""; end = time.time() + timeout
        while len(b) < n:
            b += s.s.read(n - len(b))
            if time.time() > end: raise TimeoutError(f"等 {n} 个字节，只收到 {len(b)} 个：{b[-60:]!r}")
        return b
    def ping(s, tries=20):
        """等板子回到下载程序。返回 True / False"""
        for _ in range(tries):
            s.s.reset_input_buffer(); s.s.write(b"P"); time.sleep(0.05); b = s.s.read(64)
            if b.endswith(b"K"): return True
            time.sleep(0.1)
        return False
    def need(s):
        if not s.ping(): sys.exit("板子没有回应。检查：1. 码流下载了吗 2. TX/RX 是否接反 3. 波特率 4. 按一下 BTN0 复位再试")
    def load(s, data, addr=BASE):
        s.need(); s.s.write(b"L" + struct.pack("<II", addr, len(data)) + data + struct.pack("<I", zlib.crc32(data)))
        r = s.read(1, 5 + len(data) * 10 / s.baud * 3)
        if r != b"K": sys.exit({b"E": "下载校验错误：降低波特率或检查接线", b"A": "下载地址不对"}.get(r, f"下载失败，收到 {r!r}"))
    def go(s, addr=BASE): s.s.write(b"G" + struct.pack("<I", addr)); assert s.read(1, 2) == b"K"
    def run(s, path, until=b"\r\nBOOT ", timeout=60, echo=True, send=b""):
        """下载、运行，一直收到程序结束回到下载程序为止，返回输出"""
        d = open(path, "rb").read(); s.load(d); s.go(); out = b""; last = time.time(); shown = 0
        if send: s.s.write(send)
        while until not in out:
            b = s.s.read(4096); out += b
            if b: last = time.time()
            safe = out.find(until) if until in out else max(len(out) - len(until), 0)      # 结尾标志不显示
            if echo and safe > shown: sys.stdout.write(out[shown:safe].decode(errors="replace").replace("\r", "")); sys.stdout.flush(); shown = safe
            if time.time() - last > timeout: print("\n[超时]"); break
        out = out.split(until)[0]
        if echo: print(out[shown:].decode(errors="replace").replace("\r", ""))
        time.sleep(0.1); s.s.reset_input_buffer(); return out.decode(errors="replace").replace("\r", "")
    def wait(s, mark, timeout, echo=True):
        b = b""; end = time.time() + timeout
        while not b.endswith(mark):
            b += s.s.read(1)
            if time.time() > end: raise TimeoutError(b[-200:])
        if echo: print(b.decode(errors="replace").replace("\r", ""), end="")
        return b.decode(errors="replace").replace("\r", "")

def sobel(b, img, thr, out, tmo=30):
    from PIL import Image
    im = Image.open(img).convert("L"); im.thumbnail((320, 240)); w, h = im.size; w &= ~3; im = im.crop((0, 0, w, h)); px = im.tobytes()
    b.load(open(os.path.join(ROOT, "sw/prebuilt/sobel.bin"), "rb").read()); b.go(); b.wait(b"SOBEL READY\r\n", tmo)
    b.s.write(b"S" + struct.pack("<HHH", w, h, thr) + px); assert b.read(1, tmo) == b"K", "板子拒绝了这个尺寸"
    cs, ch, ns, nh = struct.unpack("<4I", b.read(16, tmo)); sw = b.read(w * h, tmo); hw = b.read(w * h, tmo); b.wait(b"SOBEL READY\r\n", tmo, False); b.s.write(b"Q")
    ref = soft(px, w, h, thr)
    print(f"{w}x{h} 阈值 {thr}：软件 {cs} 拍，硬件 {ch} 拍，加速 {cs / ch:.1f} 倍；软件=硬件 {'是' if sw == hw else '否'}，和电脑上算的一致 {'是' if hw == ref else '否'}")
    c = Image.new("L", (w * 3 + 16, h), 128)
    for i, x in enumerate((px, sw, hw)): c.paste(Image.frombytes("L", (w, h), x), (i * (w + 8), 0))
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True); c.save(out); print("结果图（原图 | 软件 | 硬件）：", out)
    return dict(w=w, h=h, thr=thr, sw=cs, hw=ch, speedup=cs / ch, ok=sw == hw == ref)
def soft(p, w, h, thr):
    o = bytearray(w * h)
    for y in range(1, h - 1):
        for x in range(1, w - 1):
            q = lambda dy, dx: p[(y + dy) * w + x + dx]
            gx = q(-1, 1) + 2 * q(0, 1) + q(1, 1) - q(-1, -1) - 2 * q(0, -1) - q(1, -1); gy = q(1, -1) + 2 * q(1, 0) + q(1, 1) - q(-1, -1) - 2 * q(-1, 0) - q(-1, 1)
            m = abs(gx) + abs(gy); o[y * w + x] = (255 if m >= thr else 0) if thr else min(m, 255)
    return bytes(o)

def test_image(path, small=False):
    from PIL import Image, ImageDraw
    im = Image.new("L", (320, 240), 40); d = ImageDraw.Draw(im); d.ellipse((30, 50, 150, 170), fill=200); d.rectangle((190, 40, 290, 110), fill=230); d.polygon([(240, 130), (190, 215), (300, 215)], fill=150); d.line((0, 239, 319, 180), fill=255, width=4); d.text((60, 200), "RISC-V", fill=255); (im.resize((96, 72)) if small else im).save(path)

def all_tests(b, quick, sim=False):
    P = lambda n: os.path.join(ROOT, "sw/prebuilt", n + ".bin"); R = {}; os.makedirs(os.path.join(ROOT, "results"), exist_ok=True)
    print("== hello"); o = b.run(P("hello")); R["hello"] = "332833500" in o; clk = next((l.split("=")[1].split()[0] for l in o.splitlines() if l.startswith("clock")), "?"); width = next((l.split("issue width =")[1].split(",")[0].strip() for l in o.splitlines() if "issue width" in l), "?")
    print("== echo"); msg = bytes(range(32, 127)) * 4; o = b.run(P("echo"), send=msg + b"\x04"); R["echo"] = msg.decode() in o and "status 0x0" in o
    print("== irq_test"); o = b.run(P("irq_test")); R["irq"] = "0 wrong results" in o
    print("== ctest"); o = b.run(P("ctest")); ref = open(os.path.join(ROOT, "sw/ctest/expected.txt"), encoding="utf-8").read(); R["ctest"] = o.strip() == ref.strip()
    print("== sobel"); img = os.path.join(ROOT, "results", "test_input.png"); test_image(img, sim); sb = sobel(b, img, 150, os.path.join(ROOT, "results", "sobel_board.png"), 600 if sim else 30); R["sobel"] = sb["ok"]
    cm = {}
    if not quick:
        print("== coremark（要跑 10 秒以上）"); o = b.run(P("coremark"), timeout=60); R["coremark"] = "Correct operation validated" in o
        for l in o.splitlines():
            if ":" in l: k, v = l.split(":", 1); cm[k.strip()] = v.strip()
    rep = [f"# 板上测试结果", "", f"- 时间：{time.strftime('%Y-%m-%d %H:%M')}", f"- CPU 时钟：{clk} Hz，发射宽度：{width}", "", "| 测试 | 结果 |", "|---|---|"] + [f"| {k} | {'通过' if v else '**失败**'} |" for k, v in R.items()]
    rep += ["", f"Sobel {sb['w']}x{sb['h']}：软件 {sb['sw']} 拍，协处理器 {sb['hw']} 拍，加速 {sb['speedup']:.1f} 倍", ""] + [f"- {k}：{cm[k]}" for k in ("CoreMark/MHz", "CoreMark", "Iterations", "Total time (secs)", "Compiler version", "Compiler flags", "Per iteration") if k in cm]
    p = os.path.join(ROOT, "results", "board_report.md"); open(p, "w", encoding="utf-8").write("\n".join(rep) + "\n"); json.dump(dict(tests=R, clock=clk, width=width, sobel=sb, coremark=cm), open(os.path.join(ROOT, "results", "board_report.json"), "w"), indent=1, ensure_ascii=False)
    print("\n".join(rep[4:])); print("\n报告：", p); return all(R.values())

if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-p", "--port"); ap.add_argument("-b", "--baud", type=int, default=921600)
    sp = ap.add_subparsers(dest="cmd", required=True); sp.add_parser("ports"); sp.add_parser("ping")
    x = sp.add_parser("run"); x.add_argument("bin"); x = sp.add_parser("sobel"); x.add_argument("image"); x.add_argument("--thr", type=int, default=150); x.add_argument("--out", default=os.path.join(ROOT, "results", "sobel_board.png"))
    x = sp.add_parser("all"); x.add_argument("--quick", action="store_true", help="不跑 CoreMark"); x.add_argument("--sim", action="store_true", help="连的是整板仿真（慢），图缩小、等久一点")
    a = ap.parse_args()
    if a.cmd == "ports":
        from serial.tools import list_ports
        for p in list_ports.comports(): print(p.device, "-", p.description)
        sys.exit()
    if not a.port: sys.exit("用 -p 指定串口，例如 -p COM5（python tools/rvtool.py ports 可以列出来）")
    b = Board(a.port, a.baud)
    if a.cmd == "ping": print("板子有回应" if b.ping() else "没有回应"); sys.exit()
    if a.cmd == "run": b.run(a.bin, timeout=1e9)
    if a.cmd == "sobel": sobel(b, a.image, a.thr, a.out)
    if a.cmd == "all": sys.exit(0 if all_tests(b, a.quick, a.sim) else 1)
