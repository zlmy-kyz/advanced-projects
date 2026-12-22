#include "soc.h"
#include <stdarg.h>

void uart_putc(char c) { while (UART_STATUS & 1) ; UART_DATA = (uint8_t)c; }
int  uart_getc(void) { uint32_t d; while ((d = UART_DATA) >> 31) ; return d & 0xff; }
int  uart_getc_timeout(uint32_t cycles) {
  uint32_t t0 = csr_read(mcycle), d;
  while ((d = UART_DATA) >> 31) if (csr_read(mcycle) - t0 > cycles) return -1;
  return d & 0xff;
}
void uart_flush(void) { while (!(UART_STATUS & 2)) ; }
void puts_(const char *s) { while (*s) { if (*s == '\n') uart_putc('\r'); uart_putc(*s++); } }

static int put_num(uint32_t v, unsigned base, int width, char pad, int neg, int upper) {
  char b[12]; int n = 0, cnt = 0;
  do { unsigned d = v % base; b[n++] = d < 10 ? '0' + d : (upper ? 'A' : 'a') + d - 10; v /= base; } while (v);
  if (neg && pad == '0') { uart_putc('-'); cnt++; width--; neg = 0; }
  if (neg) b[n++] = '-';
  while (width > n) { uart_putc(pad); width--; cnt++; }
  cnt += n; while (n) uart_putc(b[--n]);
  return cnt;
}
// 支持 %d %u %x %X %c %s %%，宽度和补零，长度修饰 l 忽略
int printf_(const char *f, ...) {
  va_list ap; va_start(ap, f); int cnt = 0;
  for (; *f; f++) {
    if (*f != '%') { if (*f == '\n') uart_putc('\r'); uart_putc(*f); cnt++; continue; }
    f++; char pad = ' '; int w = 0;
    if (*f == '0') { pad = '0'; f++; }
    while (*f >= '0' && *f <= '9') w = w * 10 + *f++ - '0';
    while (*f == 'l') f++;
    switch (*f) {
      case 'd': { int v = va_arg(ap, int); cnt += put_num(v < 0 ? -(uint32_t)v : (uint32_t)v, 10, w, pad, v < 0, 0); break; }
      case 'u': cnt += put_num(va_arg(ap, unsigned), 10, w, pad, 0, 0); break;
      case 'x': cnt += put_num(va_arg(ap, unsigned), 16, w, pad, 0, 0); break;
      case 'X': cnt += put_num(va_arg(ap, unsigned), 16, w, pad, 0, 1); break;
      case 'c': uart_putc((char)va_arg(ap, int)); cnt++; break;
      case 's': { const char *s = va_arg(ap, const char *); while (*s) { uart_putc(*s++); cnt++; } break; }
      case '%': uart_putc('%'); cnt++; break;
      case 0: va_end(ap); return cnt;
      default: uart_putc('%'); uart_putc(*f); cnt += 2;
    }
  }
  va_end(ap); return cnt;
}

void sys_reboot(void) { uart_flush(); csr_write(mie, 0); ((void (*)(void))0x8003F000)(); __builtin_unreachable(); }

__attribute__((weak)) uint32_t trap_handler(uint32_t cause, uint32_t epc, uint32_t tval) {
  printf_("\n[trap] mcause=0x%08x mepc=0x%08x mtval=0x%08x\n", cause, epc, tval);
  extern volatile uint32_t tohost[]; tohost[0] = 0xdead0001 | (cause << 4);
  sys_reboot();
}

void *memcpy(void *d, const void *s, size_t n) {
  char *a = d; const char *b = s;
  if ((((uintptr_t)a | (uintptr_t)b) & 3) == 0) for (; n >= 4; n -= 4, a += 4, b += 4) *(uint32_t *)a = *(const uint32_t *)b;
  while (n--) { *a++ = *b++; __asm__(""); }
  return d;
}
void *memset(void *d, int c, size_t n) {
  char *a = d;
  if (((uintptr_t)a & 3) == 0) { uint32_t w = (c & 0xff) * 0x01010101u; for (; n >= 4; n -= 4, a += 4) *(uint32_t *)a = w; }
  while (n--) { *a++ = c; __asm__(""); }
  return d;
}
