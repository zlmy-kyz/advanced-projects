// Sobel 边缘检测：软件和 NICE 协处理器对比
// 上电先跑自测（合成图，几种尺寸），然后等电脑命令：
//   'S' 宽(2) 高(2) 阈值(2) 像素…  → 回 'K'，软件周期(4) 硬件周期(4) 软件非0个数(4) 硬件非0个数(4)，软件结果，硬件结果
//   'T' 再跑一次自测       'Q' 退出
#include "../common/soc.h"
#include "../common/nice.h"
#define MAXW 320
#define MAXH 240
static uint8_t src[MAXW * MAXH] __attribute__((aligned(16)));
static uint8_t out_sw[MAXW * MAXH] __attribute__((aligned(16)));
static uint8_t out_hw[MAXW * MAXH] __attribute__((aligned(16)));

// 软件版：逐列滑动，每个像素只新算一列，-O3 编译
__attribute__((noipa, optimize("O3"))) static uint32_t sobel_sw(const uint8_t *s, uint8_t *d, int w, int h, int thr) {
  uint32_t nz = 0;
  for (int x = 0; x < w; x++) d[x] = d[(h - 1) * w + x] = 0;
  for (int y = 1; y < h - 1; y++) {
    const uint8_t *a = s + (y - 1) * w, *b = a + w, *c = b + w; uint8_t *o = d + y * w;
    int s0 = a[0] + 2 * b[0] + c[0], d0 = c[0] - a[0];        // 左列：加权和（给 Gx）、上下差（给 Gy）
    int s1 = a[1] + 2 * b[1] + c[1], d1 = c[1] - a[1];
    o[0] = o[w - 1] = 0;
    for (int x = 1; x < w - 1; x++) {
      int a2 = a[x + 1], c2 = c[x + 1], s2 = a2 + 2 * b[x + 1] + c2, d2 = c2 - a2;
      int gx = s2 - s0, gy = d0 + 2 * d1 + d2;
      if (gx < 0) gx = -gx;
      if (gy < 0) gy = -gy;
      int m = gx + gy;
      m = thr ? (m >= thr ? 255 : 0) : (m > 255 ? 255 : m);
      o[x] = m; nz += m != 0;
      s0 = s1; s1 = s2; d0 = d1; d1 = d2;
    }
  }
  return nz;
}
typedef struct { uint32_t cs, ch, ns, nh; int ok; } res_t;
static res_t compare(int w, int h, int thr) {
  res_t r; uint32_t t;
  t = csr_read(mcycle); r.ns = sobel_sw(src, out_sw, w, h, thr); r.cs = csr_read(mcycle) - t;
  t = csr_read(mcycle);
  conv_cfg(w, h, thr); conv_addr(src, out_hw); r.nh = conv_run(0, h);
  __asm__ volatile("" :: "r"(r.nh)); r.ch = csr_read(mcycle) - t;
  r.ok = r.ns == r.nh;
  for (int i = 0; i < w * h; i++) if (out_sw[i] != out_hw[i]) { r.ok = 0; break; }
  return r;
}
static void pattern(int w, int h) {               // 圆、方块、斜纹加一点噪声
  uint32_t z = 12345;
  for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
    int dx = x - w / 3, dy = y - h / 2, v = 40;
    if (dx * dx + dy * dy < h * h / 9) v = 200;
    if (x > w * 5 / 8 && x < w * 7 / 8 && y > h / 4 && y < h * 3 / 4) v = ((x + y) & 8) ? 230 : 90;
    z = z * 1103515245 + 12345; src[y * w + x] = v + (z >> 28);
  }
}
static int selftest(void) {
  static const uint16_t S[][3] = {{16, 8, 0}, {32, 32, 100}, {64, 64, 0}, {64, 64, 200}, {160, 120, 150}, {320, 240, 150}};
  int bad = 0;
  printf_("\n   size   thr   sw cycles   hw cycles  speedup  sw cyc/px  edge px  match\n");
  for (unsigned i = 0; i < sizeof S / sizeof S[0]; i++) {
    int w = S[i][0], h = S[i][1]; pattern(w, h);
    res_t r = compare(w, h, S[i][2]); uint32_t sp = r.cs * 10 / r.ch, pp = r.cs * 10 / (w * h);
    printf_("%4dx%3d %5d %11u %11u %6u.%ux %8u.%u %8u  %s\n", w, h, S[i][2], r.cs, r.ch, sp / 10, sp % 10, pp / 10, pp % 10, r.nh, r.ok ? "OK" : "DIFF");
    bad += !r.ok;
  }
  // 协处理器工作时 CPU 继续算不访存的指令：长指令用 itag 跟踪，只有用到结果时才等
  pattern(64, 64); conv_cfg(64, 64, 0); conv_addr(src, out_hw);
  uint32_t t0 = csr_read(mcycle), n = conv_run(0, 64); __asm__ volatile("" :: "r"(n)); uint32_t t1 = csr_read(mcycle), a = 1, b = 7;
  for (int i = 0; i < 1000; i++) { a = a * 31 + b; b ^= a >> 5; }
  __asm__ volatile("" :: "r"(a), "r"(b)); uint32_t t2 = csr_read(mcycle), m = conv_run(0, 64), c = 1, d = 7;
  for (int i = 0; i < 1000; i++) { c = c * 31 + d; d ^= c >> 5; }
  __asm__ volatile("" :: "r"(c), "r"(d), "r"(m)); uint32_t t3 = csr_read(mcycle);
  printf_("overlap: conv %u + loop %u cycles one by one, %u cycles together, %s\n", t1 - t0, t2 - t1, t3 - t2, (a == c && b == d && n == m) ? "OK" : "DIFF");
  bad += !(a == c && b == d && n == m);
  // 4 路点积：连续发 4 条，靠 itag 区分结果
  uint32_t t4 = csr_read(mcycle); int32_t h1 = 0, s1 = 0;
  for (int i = 0; i < 256; i += 4) h1 += dot4(i * 0x01030507u, ((uint32_t *)src)[i]) + dot4(i * 0x11131517u, ((uint32_t *)src)[i + 1]) + dot4(i * 0x21232527u, ((uint32_t *)src)[i + 2]) + dot4(i * 0x31333537u, ((uint32_t *)src)[i + 3]);
  uint32_t t5 = csr_read(mcycle);
  for (int i = 0; i < 256; i += 4) for (int j = 0; j < 4; j++) { uint32_t k = i * (0x01030507u + 0x10101010u * j); for (int q = 0; q < 4; q++) s1 += (int8_t)(k >> (8 * q)) * src[4 * (i + j) + q]; }
  __asm__ volatile("" :: "r"(s1)); uint32_t t6 = csr_read(mcycle);
  printf_("dot4: hw %u cycles, sw %u cycles, %s\n", t5 - t4, t6 - t5, h1 == s1 ? "OK" : "DIFF");
  return bad + (h1 != s1);
}
static uint32_t get(int n) { uint32_t v = 0; for (int i = 0; i < n; i++) v |= (uint32_t)uart_getc() << (8 * i); return v; }
static void put32(uint32_t v) { for (int i = 0; i < 4; i++) uart_putc(v >> (8 * i)); }
int main(void) {
  int bad = selftest();
  for (;;) {
    printf_("SOBEL READY\n");
    int c = uart_getc();
    if (c == 'Q') break;
    if (c == 'T') bad += selftest();
    if (c == 'S') {
      uint32_t w = get(2), h = get(2), thr = get(2);
      if (w < 4 || w > MAXW || (w & 3) || h < 3 || h > MAXH) { uart_putc('E'); continue; }
      for (uint32_t i = 0; i < w * h; i++) src[i] = uart_getc();
      res_t r = compare(w, h, thr); bad += !r.ok;
      uart_putc('K'); put32(r.cs); put32(r.ch); put32(r.ns); put32(r.nh);
      for (uint32_t i = 0; i < w * h; i++) uart_putc(out_sw[i]);
      for (uint32_t i = 0; i < w * h; i++) uart_putc(out_hw[i]);
    }
  }
  return bad;
}
