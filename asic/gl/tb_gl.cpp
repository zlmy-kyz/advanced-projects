// netlist testbench: real power-up (random flops, random SRAM), boot copy, serial 'G' command, program output on the serial line
// Vchip prog.bin [max cycles] [rx file]
#include "Vchip.h"
#include "verilated.h"
#include "svdpi.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <random>
#include <string>
#include <vector>
static std::vector<std::vector<uint32_t>> M; static int ix[4][4]; static std::mt19937 R(1);
extern "C" int sram_new(const char* n, int w) { M.emplace_back(w); for (auto& x : M.back()) x = R(); const char* p = strstr(n, "g_bank["); int b = p[7] - '0'; p = strstr(n, "g_d["); int d = p[4] - '0'; ix[b][d] = M.size() - 1; return M.size() - 1; }
extern "C" int sram_rd(int id, int a) { return M[id][a]; }
extern "C" void sram_wr(int id, int a, int d, int m) { M[id][a] = (M[id][a] & ~m) | (d & m); }
static uint32_t& ram(uint32_t wa) { return M[ix[wa & 3][wa >> 12 & 3]][wa >> 2 & 1023]; }
int main(int c, char** v) {
  auto ctx = new VerilatedContext; ctx->randReset(2); int seed = getenv("SEED") ? atoi(getenv("SEED")) : 5; ctx->randSeed(seed); R.seed(seed);
  auto d = new Vchip(ctx); uint64_t maxc = c > 2 ? strtoull(v[2], 0, 0) : 3000000; std::deque<uint8_t> rx, later; if (c > 3) { FILE* f = fopen(v[3], "rb"); int x; while ((x = fgetc(f)) != EOF) later.push_back(x); fclose(f); }
  const int SLOW = getenv("BITS") ? atoi(getenv("BITS")) : 868; int bit = SLOW; int txs = 0, txc = 0, rxs = 0, rxc = 0; uint8_t txb = 0; uint16_t sh = 0; std::string out; bool started = false; uint64_t t0 = 0, cyc = 0;
  d->uart_rxd = 1; d->btn = 0; d->sw = 0; d->clk = 0; d->rst = 1; d->eval();
  for (; cyc < maxc; cyc++) {
    d->rst = cyc < 12; d->clk = 1; d->eval(); d->clk = 0; d->eval();
    if (txs == 0) { if (cyc > 20 && !d->uart_txd) { txs = 1; txc = bit + bit / 2; } }
    else if (--txc == 0) { txc = bit; if (txs <= 8) { txb = txb >> 1 | (d->uart_txd ? 0x80 : 0); txs++; } else { if (!d->uart_txd) { printf("\nbad stop bit at %llu\n", (unsigned long long)cyc); return 1; } if (started) { putchar(txb); fflush(stdout); } out += (char)txb; txs = 0; } }
    if (rxs == 0) { if (!rx.empty() && ++rxc > 40) { sh = 0x200 | rx.front() << 1; rx.pop_front(); rxs = 10; rxc = bit; d->uart_rxd = 0; } }
    else if (--rxc == 0) { sh >>= 1; if (--rxs) { d->uart_rxd = sh & 1; rxc = bit; } else { d->uart_rxd = 1; rxc = 0; } }
    if (!started && t0 == 0 && out.size() >= 11) {                     // "\r\nBOOT " + 4 id bytes: the boot program copied from ROM is alive
      printf("boot prompt after %llu cycles\n", (unsigned long long)cyc); FILE* f = fopen(v[1], "rb"); std::vector<uint8_t> p(60 << 10); size_t n = fread(p.data(), 1, p.size(), f); fclose(f);
      for (size_t i = 0; i < (n + 3) / 4; i++) { uint32_t w; memcpy(&w, &p[i * 4], 4); ram(i) = w; }
      // stub at 0x8000EE00: speed up the serial port (DIV = 15), then jump to the program:  lui t0,0x10000 ; li t1,15 ; sw t1,8(t0) ; lui t0,0x80000 ; jr t0
      uint32_t st[] = {0x100002b7, 0x00f00313, 0x0062a423, 0x800002b7, 0x00028067}; for (int i = 0; i < 5; i++) ram((0xEE00 >> 2) + i) = st[i];
      for (int b : {0x47, 0x00, 0xEE, 0x00, 0x80}) rx.push_back((uint8_t)b); t0 = cyc; out.clear(); }
    if (t0 && !started && out.size() >= 1) { if (out[0] != 'K') { printf("no K, got %02x\n", (uint8_t)out[0]); return 1; } started = true; bit = 16; txs = 0; t0 = cyc; out.clear(); rx = later; rxc = -5000; }   // give the stub time to change the divider before anything is sent
    if (started && out.size() > 12 && out.find("\r\nBOOT ") != std::string::npos) { printf("\n[back in the boot program after %llu cycles]\n", (unsigned long long)(cyc - t0)); return 0; }
  }
  printf("\n[cycle limit, %zu characters received]\n", out.size()); return 2;
}
