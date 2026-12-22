// 串口回显，用接收中断。收到 Ctrl-D（0x04）结束
#include "../common/soc.h"
static volatile uint8_t  buf[256];
static volatile uint32_t wr, stop, nirq;
uint32_t trap_handler(uint32_t cause, uint32_t epc, uint32_t tval) {
  if (cause == 0x8000000Bu) {                       // 外部中断 = UART
    uint32_t d; nirq++;
    while (!((d = UART_DATA) >> 31)) { if ((d & 0xff) == 4) stop = 1; else buf[wr++ & 255] = d; }
    return epc;
  }
  printf_("unexpected trap %x at %x (%x)\n", cause, epc, tval);
  sys_reboot();
}
int main(void) {
  uint32_t rd = 0;
  printf_("\necho ready, Ctrl-D to quit\n");
  UART_IE = 1; csr_set(mie, 0x800); csr_set(mstatus, 8);
  while (!stop || rd != wr) if (rd != wr) uart_putc(buf[rd++ & 255]);
  csr_clear(mstatus, 8); UART_IE = 0;
  printf_("\n%u bytes, %u interrupts, status 0x%x\n", rd, nirq, UART_STATUS & 0x18);
  return (UART_STATUS & 0x18) != 0;
}
