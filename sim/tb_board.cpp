// 整板仿真：fpga_top + 上电内容（下载程序），串口接到一个虚拟串口上，电脑端脚本可以像连真板一样连它
#include "Vfpga_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <fcntl.h>
#include <memory>
#include <poll.h>
#include <termios.h>
#include <unistd.h>
int main(int argc, char** argv) {
  auto ctx = std::make_unique<VerilatedContext>(); auto d = std::make_unique<Vfpga_top>(ctx.get());
  int m = posix_openpt(O_RDWR | O_NOCTTY | O_NONBLOCK); grantpt(m); unlockpt(m);
  termios t; int s = open(ptsname(m), O_RDWR | O_NOCTTY); tcgetattr(s, &t); cfmakeraw(&t); tcsetattr(s, TCSANOW, &t);     // 留着从端不关，避免对方断开后读到错误
  printf("%s\n", ptsname(m)); fflush(stdout);
  const int BIT = 16; int txs = 0, txc = 0, rxs = 0, rxc = 0; uint8_t txb = 0; uint16_t sh = 0; std::deque<uint8_t> rx; uint8_t led = 0;
  d->btn = 0; d->sw = 0; d->uart_rx = 1; d->clk125 = 0;
  for (uint64_t c = 0;; c++) {
    d->clk125 = 1; d->eval(); d->clk125 = 0; d->eval();
    if (c < 60) continue;
    if (txs == 0) { if (!d->uart_tx) { txs = 1; txc = BIT + BIT / 2; } }
    else if (--txc == 0) { txc = BIT; if (txs <= 8) { txb = txb >> 1 | (d->uart_tx ? 0x80 : 0); txs++; } else { while (write(m, &txb, 1) != 1) usleep(100); txs = 0; } }
    if (rxs) { if (--rxc == 0) { sh >>= 1; if (--rxs) { d->uart_rx = sh & 1; rxc = BIT; } } }
    else if (!rx.empty()) { sh = 0x200 | rx.front() << 1; rx.pop_front(); rxs = 10; rxc = BIT; d->uart_rx = 0; }
    if ((c & 1023) == 0 && rx.size() < 4096) { uint8_t b[1024]; int n = read(m, b, sizeof b); for (int i = 0; i < n; i++) rx.push_back(b[i]); }
    if (d->led != led) { led = d->led; fprintf(stderr, "[led %x @%llu]\n", led, (unsigned long long)c); }
  }
}
