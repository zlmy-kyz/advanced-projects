// 最简单的板上程序：打印字符串、系统信息，LED 显示拨码开关和按键
#include "../common/soc.h"
int main(void) {
  printf_("\nHello from a self-made RISC-V core on PYNQ-Z2!\n");
  printf_("clock = %u Hz, issue width = %u, misa = 0x%08x\n", SYS_CLKHZ, SYS_ID & 0xf, csr_read(misa));
  volatile uint32_t n = 1000;                       // 不让编译器直接算出答案
  uint32_t t0 = csr_read(mcycle), i0 = csr_read(minstret), s = 0;
  for (uint32_t i = 0; i < n; i++) { s += i * i; __asm__ volatile("" : "+r"(s)); }
  uint32_t t1 = csr_read(mcycle), i1 = csr_read(minstret);
  printf_("sum of squares 0..999 = %u, %u cycles, %u instructions\n", s, t1 - t0, i1 - i0);
  GPIO_LED = GPIO_IN & 0xf;
  return s == 332833500 ? 0 : 1;
}
