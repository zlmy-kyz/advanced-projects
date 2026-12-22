// 自写 C 测试。同一份源码也用电脑上的 GCC 编译（-DHOST），两边的输出逐字节比较（scripts/ctest.py）
#ifdef HOST
#include <stdio.h>
#include <stdint.h>
#include <stddef.h>
#define printf_ printf
#else
#include "../common/soc.h"
#endif
typedef struct { uint8_t a; int16_t b; int32_t c; uint8_t d[5]; int64_t e; } rec_t;
static uint32_t seed = 2463534242u;
static uint32_t rnd(void) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return seed; }
static uint32_t crc(const void *p, size_t n) { const uint8_t *b = p; uint32_t c = ~0u; while (n--) { c ^= *b++; for (int i = 0; i < 8; i++) c = c & 1 ? c >> 1 ^ 0xedb88320u : c >> 1; } return ~c; }
static int32_t A[512], T[512];
static void quick(int32_t *a, int l, int r) { if (l >= r) return; int32_t p = a[(l + r) / 2]; int i = l, j = r; while (i <= j) { while (a[i] < p) i++; while (a[j] > p) j--; if (i <= j) { int32_t t = a[i]; a[i++] = a[j]; a[j--] = t; } } quick(a, l, j); quick(a, i, r); }
static void merge(int32_t *a, int n) { if (n < 2) return; int m = n / 2; merge(a, m); merge(a + m, n - m); int i = 0, j = m, k = 0; while (i < m && j < n) T[k++] = a[j] < a[i] ? a[j++] : a[i++]; while (i < m) T[k++] = a[i++]; while (j < n) T[k++] = a[j++]; for (i = 0; i < n; i++) a[i] = T[i]; }
static int ack(int m, int n) { return m == 0 ? n + 1 : n == 0 ? ack(m - 1, 1) : ack(m - 1, ack(m, n - 1)); }
static int (*const op[4])(int, int) = {0};
static int f_add(int a, int b) { return a + b; } static int f_sub(int a, int b) { return a - b; } static int f_mul(int a, int b) { return a * b; } static int f_xor(int a, int b) { return a ^ b; }
static int sw(int x) { switch (x) { case 0: return 11; case 1: return 23; case 2: return 5; case 3: return 99; case 4: return -7; case 7: return 1000; case 9: return 42; default: return x * 3; } }
static uint32_t isqrt(uint32_t v) { uint32_t r = 0, b = 1u << 30; while (b > v) b >>= 2; while (b) { if (v >= r + b) { v -= r + b; r = (r >> 1) + b; } else r >>= 1; b >>= 2; } return r; }
static int queens(int n, uint32_t c, uint32_t l, uint32_t r) { if (c == (1u << n) - 1) return 1; int k = 0; for (uint32_t f = ~(c | l | r) & ((1u << n) - 1); f; f &= f - 1) { uint32_t b = f & -f; k += queens(n, c | b, (l | b) << 1, (r | b) >> 1); } return k; }
int main(void) {
  (void)op;
  for (int i = 0; i < 512; i++) A[i] = rnd(); quick(A, 0, 511); printf_("quicksort  %08x %d %d\n", crc(A, sizeof A), (int)A[0], (int)A[511]);
  for (int i = 0; i < 512; i++) A[i] = rnd() % 1000; merge(A, 512); printf_("mergesort  %08x %d %d\n", crc(A, sizeof A), (int)A[0], (int)A[511]);
  static int32_t X[12][12], Y[12][12], Z[12][12]; for (int i = 0; i < 144; i++) { X[i / 12][i % 12] = (int)(rnd() % 200) - 100; Y[i / 12][i % 12] = (int)(rnd() % 200) - 100; }
  for (int i = 0; i < 12; i++) for (int j = 0; j < 12; j++) { int s = 0; for (int k = 0; k < 12; k++) s += X[i][k] * Y[k][j]; Z[i][j] = s; } printf_("matmul     %08x\n", crc(Z, sizeof Z));
  uint32_t h = 0; for (int i = 0; i < 300; i++) { int32_t a = rnd(), b = i % 7 ? (int32_t)(rnd() >> (i % 31)) : (i % 2 ? -1 : 3); if (!b) b = 1; if (a == INT32_MIN) a++; h = h * 31 + a / b; h = h * 31 + a % b; h = h * 31 + (uint32_t)a / (uint32_t)b; h = h * 31 + (uint32_t)a % (uint32_t)b; } printf_("divide     %08x\n", h);
  uint64_t q = 1; for (int i = 1; i < 60; i++) { q = q * 6364136223846793005ull + rnd(); q ^= q >> (i % 63); q += (uint64_t)rnd() << 32; if (i % 5 == 0) q /= (rnd() | 1); if (i % 7 == 0) q = (uint64_t)((int64_t)q >> 3) % 1000000007ull; } printf_("int64      %08x%08x\n", (uint32_t)(q >> 32), (uint32_t)q);
  static rec_t R[20]; for (int i = 0; i < 20; i++) { rec_t t = {(uint8_t)rnd(), (int16_t)rnd(), (int32_t)rnd(), {(uint8_t)i, 1, 2, 3, (uint8_t)rnd()}, (int64_t)rnd() * -3}; R[(i * 7) % 20] = t; } h = 0; for (int i = 0; i < 20; i++) h = h * 131 + R[i].a + R[i].b * 3 + R[i].c + R[i].d[4] + (uint32_t)(R[i].e >> 5); printf_("struct     %08x\n", h);
  int (*const fn[4])(int, int) = {f_add, f_sub, f_mul, f_xor}; int v = 1; for (int i = 0; i < 200; i++) v = fn[rnd() & 3](v, i + 3) + sw(i % 12); printf_("dispatch   %d\n", v);
  h = 0; for (uint32_t i = 0; i < 400; i++) h += isqrt(rnd()); printf_("isqrt      %u\n", h);
  printf_("ackermann  %d, queens %d\n", ack(2, 6), queens(7, 0, 0, 0));
  char s[64]; int n = 0; for (int i = 0; i < 63; i++) s[n++] = 'a' + rnd() % 26; s[n] = 0; for (int i = 0; i < n / 2; i++) { char c = s[i]; s[i] = s[n - 1 - i]; s[n - 1 - i] = c; } printf_("string     %s\n", s);
  int8_t sb = -5; int16_t sh = -300; uint8_t ub = 250; uint16_t uh = 65000; sb = (int8_t)(sb * 77); sh = (int16_t)(sh * 113); ub += 10; uh = (uint16_t)(uh * 3); printf_("narrow     %d %d %u %u\n", sb, sh, ub, uh);
  return 0;
}
