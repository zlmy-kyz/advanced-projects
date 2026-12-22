// 中断测试：定时器中断、软件中断、UART 发送空中断，主程序同时在算东西，检查现场没有被破坏
#include "../common/soc.h"
static volatile uint32_t nt, ns, ne;
static uint32_t period = 30;
uint32_t trap_handler(uint32_t cause, uint32_t epc, uint32_t tval) {
  switch (cause) {
    case 0x80000007u: nt++; CLINT_MTIMECMPL = CLINT_MTIMEL + period; period = period * 5 % 97 + 5; break;
    case 0x80000003u: ns++; CLINT_MSIP = 0; break;
    case 0x8000000Bu: ne++; UART_IE = 0; break;
    default: printf_("trap %x at %x (%x)\n", cause, epc, tval); sys_reboot();
  }
  return epc;
}
__attribute__((noipa)) static uint32_t work(uint32_t n) {
  uint32_t a = 1, b = 2, c = 3;
  for (uint32_t i = 0; i < n; i++) { a = a * 1103515245u + 12345u; b ^= a >> 7; c += b / ((a & 15) + 1); }
  return a ^ b ^ c;
}
int main(void) {
  uint32_t ref = work(3000);
  CLINT_MTIMECMPH = 0; CLINT_MTIMECMPL = CLINT_MTIMEL + 50;
  csr_set(mie, 0x888); csr_set(mstatus, 8);
  uint32_t bad = 0;
  for (int k = 0; k < 5; k++) { CLINT_MSIP = 1; UART_IE = 2; if (work(3000) != ref) bad++; }
  csr_clear(mstatus, 8);
  printf_("\ntimer %u, software %u, uart %u interrupts, %u wrong results\n", nt, ns, ne, bad);
  return !(nt > 20 && ns == 5 && ne == 5 && bad == 0);
}
