// 只用参考模型跑一个 ELF（不涉及 RTL），串口输出打印到屏幕
#include "iss.h"
int main(int c, char** v) {
  Iss s(256 << 10); Elf e; if (!e.open(v[1])) { puts("打不开 ELF"); return 2; }
  e.load(s.ram, s.ram_mask); s.pc = e.entry(); uint32_t th = 0; e.sym("tohost", th);
  uint64_t n = 0, lim = c > 2 ? strtoull(v[2], 0, 0) : 400000000ull;
  for (; n < lim; n++) {
    Commit k = s.step();
    if (k.nondet && k.rd_we) { uint32_t csr = k.insn >> 20; s.x[k.rd] = (csr & 0x80) ? n >> 32 : n; }
    if (k.load && k.mmio && k.rd_we) s.x[k.rd] = k.addr == 0x10000004 ? 6 : k.addr == 0x10000000 ? 0x80000000u : 0;
    if (k.store && k.addr == 0x10000000) putchar(k.wdata & 0xff);
    if (k.store && k.addr == th && k.wdata) { printf("\ntohost=0x%x  指令数=%llu\n", k.wdata, (unsigned long long)n); return k.wdata != 1; }
  }
  puts("超过指令上限"); return 3;
}
