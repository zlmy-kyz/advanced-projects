// Sobel / 卷积协处理器的行为模型，和 rtl/nice/nice_sobel.sv 的指令定义一致。只管结果，不管周期
#pragma once
#include "iss.h"
#include <algorithm>
struct NiceModel {
  static constexpr uint32_t MAXW = 320;
  uint32_t w = 0, h = 0, thr = 0, src = 0, dst = 0;
  int k[2][9] = {{-1, 0, 1, -2, 0, 2, -1, 0, 1}, {-1, -2, -1, 0, 0, 0, 1, 2, 1}};
  static int s4(uint32_t v) { return int(v & 15) - ((v & 8) ? 16 : 0); }
  bool exec(Iss& s, Commit& c, uint32_t insn, uint32_t a, uint32_t b, uint32_t& rd) {
    rd = 0;
    switch (insn >> 25 & 7) {
      case 0: w = a & 0xffff; h = a >> 16; thr = b > 2047 ? 2047 : b; break;
      case 1: src = a; dst = b; break;
      case 2: { int g = b >> 4 & 1; for (int i = 0; i < 8; i++) k[g][i] = s4(a >> (4 * i)); k[g][8] = s4(b); break; }
      case 3: rd = run(s, a, b); break;
      case 4: { int32_t t = 0; for (int i = 0; i < 4; i++) t += int8_t(a >> (8 * i)) * int32_t(b >> (8 * i) & 255); rd = t; break; }
      case 5: c.nondet = true; break;
    }
    return true;
  }
  uint32_t run(Iss& s, uint32_t r0, uint32_t n) {
    uint64_t top = uint64_t(Iss::RAM_BASE) + s.ram.size(), sz = uint64_t(w) * h;
    if (w < 4 || w > MAXW || (w & 3) || !h || h > 1023 || (src & 3) || (dst & 3) || !s.in_ram(src) || !s.in_ram(dst) || src + sz > top || dst + sz > top || uint64_t(r0) + n > h) return ~0u;
    // 读写顺序和硬件一样：第 y 行输出之前读到第 y+1 行，读过的行存在行缓冲里（原图和结果重叠时才看得出区别）
    uint32_t nz = 0, next = r0 ? r0 - 1 : 0; std::vector<uint8_t> line(w), buf[3];
    for (uint32_t y = r0; y < r0 + n; y++) {
      bool edge = y == 0 || y == h - 1;
      for (; !edge && next <= y + 1; next++) { auto* p = &s.ram[(src + next * w) & s.ram_mask]; buf[next % 3].assign(p, p + w); }
      for (uint32_t x = 0; x < w; x++) {
        int g[2] = {0, 0};
        if (edge || x == 0 || x == w - 1) { line[x] = 0; continue; }
        for (int q = 0; q < 2; q++) for (int i = 0; i < 9; i++) g[q] += k[q][i] * buf[(y + i / 3 - 1) % 3][x + i % 3 - 1];
        int m = std::abs(g[0]) + std::abs(g[1]);
        line[x] = thr ? (m >= int(thr) ? 255 : 0) : std::min(m, 255); nz += line[x] != 0;
      }
      memcpy(&s.ram[(dst + y * w) & s.ram_mask], line.data(), w);
    }
    return nz;
  }
};
