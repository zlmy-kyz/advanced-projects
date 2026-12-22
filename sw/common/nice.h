// NICE 协处理器指令的 C 封装，编码见 rtl/nice/nice_sobel.sv
#pragma once
#include <stdint.h>
#define NICE_R(f3, f7, a, b) ({ uint32_t r_; __asm__ volatile(".insn r 0x0b, " #f3 ", " #f7 ", %0, %1, %2" : "=r"(r_) : "r"(a), "r"(b) : "memory"); r_; })
#define NICE_W(f3, f7, a, b) __asm__ volatile(".insn r 0x0b, " #f3 ", " #f7 ", x0, %0, %1" :: "r"(a), "r"(b) : "memory")
static inline void     conv_cfg(uint32_t w, uint32_t h, uint32_t thr) { NICE_W(3, 0, w | h << 16, thr); }
static inline void     conv_addr(const void *src, void *dst)          { NICE_W(3, 1, (uint32_t)src, (uint32_t)dst); }
static inline void     conv_kern(uint32_t c0_7, uint32_t c8, uint32_t axis) { NICE_W(3, 2, c0_7, (c8 & 15) | axis << 4); }
static inline uint32_t conv_run(uint32_t row, uint32_t n)             { return NICE_R(7, 3, row, n); }
static inline uint32_t conv_cycles(void) { uint32_t r; __asm__ volatile(".insn r 0x0b, 4, 5, %0, x0, x0" : "=r"(r)); return r; }
// 纯计算，不碰内存，可以和别的指令重叠
static inline int32_t  dot4(uint32_t s8x4, uint32_t u8x4) { int32_t r; __asm__(".insn r 0x0b, 7, 4, %0, %1, %2" : "=r"(r) : "r"(s8x4), "r"(u8x4)); return r; }
// 9 个 4 位有符号系数打包成 kern 指令的参数
#define K4(x) ((uint32_t)(x) & 15)
#define KPACK(a, b, c, d, e, f, g, h) (K4(a) | K4(b) << 4 | K4(c) << 8 | K4(d) << 12 | K4(e) << 16 | K4(f) << 20 | K4(g) << 24 | K4(h) << 28)
