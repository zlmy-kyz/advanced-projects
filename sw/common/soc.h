// SoC 的地址映射和常用函数
#pragma once
#include <stdint.h>
#include <stddef.h>

#ifndef CLK_HZ
#define CLK_HZ 100000000u
#endif

#define REG32(a) (*(volatile uint32_t *)(a))
#define CLINT_MSIP      REG32(0x02000000)
#define CLINT_MTIMECMPL REG32(0x02004000)
#define CLINT_MTIMECMPH REG32(0x02004004)
#define CLINT_MTIMEL    REG32(0x0200BFF8)
#define CLINT_MTIMEH    REG32(0x0200BFFC)

#define UART_DATA   REG32(0x10000000)  // 写：发一个字节；读：[7:0] 收到的字节，[31] = 1 表示没有数据
#define UART_STATUS REG32(0x10000004)  // [0] 发送 FIFO 满 [1] 发送全部完成 [2] 接收 FIFO 空 [3] 接收溢出 [4] 帧错误；写 1 清 [3][4]
#define UART_DIV    REG32(0x10000008)  // 每个 bit 的时钟数 - 1
#define UART_IE     REG32(0x1000000C)  // [0] 收到数据中断 [1] 发送 FIFO 空中断
#define UART_LEVEL  REG32(0x10000010)  // [15:0] 发送 FIFO 里的个数 [31:16] 接收 FIFO 里的个数

#define GPIO_LED    REG32(0x10001000)  // [3:0] LED
#define GPIO_IN     REG32(0x10001004)  // [3:0] 按键 [5:4] 拨码开关
#define SYS_CLKHZ   REG32(0x10001008)  // CPU 时钟频率（Hz），由硬件参数给出
#define SYS_ID      REG32(0x1000100C)

#define csr_read(r)     ({ uint32_t v_; __asm__ volatile("csrr %0, " #r : "=r"(v_)); v_; })
#define csr_write(r, v) __asm__ volatile("csrw " #r ", %0" :: "rK"(v))
#define csr_set(r, v)   __asm__ volatile("csrs " #r ", %0" :: "rK"(v))
#define csr_clear(r, v) __asm__ volatile("csrc " #r ", %0" :: "rK"(v))

static inline uint64_t rdcycle64(void) {
  uint32_t h, l, h2;
  do { h = csr_read(mcycleh); l = csr_read(mcycle); h2 = csr_read(mcycleh); } while (h != h2);
  return ((uint64_t)h << 32) | l;
}
static inline uint64_t rdinstret64(void) {
  uint32_t h, l, h2;
  do { h = csr_read(minstreth); l = csr_read(minstret); h2 = csr_read(minstreth); } while (h != h2);
  return ((uint64_t)h << 32) | l;
}

void uart_putc(char c);
int  uart_getc(void);           // 一直等到有数据
int  uart_getc_timeout(uint32_t cycles);  // 超时返回 -1
void uart_flush(void);
void puts_(const char *s);
int  printf_(const char *fmt, ...);
void sys_reboot(void) __attribute__((noreturn));   // 回到下载程序
uint32_t trap_handler(uint32_t cause, uint32_t epc, uint32_t tval);  // 弱符号，程序可以自己定义；返回新的 mepc
