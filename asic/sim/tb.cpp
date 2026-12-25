// 仿真平台：每提交一条指令，参考模型走一步，逐项比较（pc、指令、写回值、store 地址和数据、异常、中断）；
// 结束时整个 RAM 逐字节比较。
#include "Vsoc.h"
#include "Vsoc___024root.h"
#include "Vsoc_soc.h"
#include "Vsoc_tcm.h"
#include "Vsoc_tcm_bank.h"
#include "tcm_banks.h"                           // sim/build.sh 生成：各个 bank 的类名随 Verilator 版本变
#include "verilated.h"
#ifdef TRACE
#include "verilated_vcd_c.h"
#endif
#include "../model/iss.h"
#include "../model/nice_model.h"
#include <deque>
#include <memory>
#ifndef ISSUE_W
#define ISSUE_W 3
#endif
static constexpr int BIT = 16;                   // 仿真里每个串口 bit 16 拍
#define BANK(i) dut->soc->u_ram->g_bank__BRA__##i##__KET____DOT__u->mem

struct Bits { const uint32_t* w; uint32_t get(int lo, int n) const { uint64_t v = w[lo / 32] | (uint64_t)w[lo / 32 + 1] << 32; return (v >> (lo % 32)) & (n == 32 ? 0xffffffffull : (1ull << n) - 1); } };

int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IOFBF, 1 << 16);
  std::string elf, rxf, vcd; uint64_t maxc = 200000000; int watch = -1; bool stopff = false, quiet = false, nocheck = false, boot = false, stat = false; int rxgap = 0; std::string expect;
  for (int i = 1; i < argc; i++) { std::string a = argv[i];
    if (a == "--max") maxc = strtoull(argv[++i], 0, 0); else if (a == "--rx") rxf = argv[++i]; else if (a == "--vcd") vcd = argv[++i]; else if (a == "-q") quiet = true;
    else if (a == "--nocheck") nocheck = true; else if (a == "--boot") boot = true; else if (a == "--stat") stat = true; else if (a == "--stop-fetch-fault") stopff = true; else if (a == "--watch") watch = atoi(argv[++i]); else elf = a; }
  auto ctx = std::make_unique<VerilatedContext>(); if (const char* e = getenv("SEED")) { ctx->randReset(2); ctx->randSeed(atoi(e)); }  /* 上电随机值 */  auto dut = std::make_unique<Vsoc>(ctx.get());
  Iss iss(64 << 10); NiceModel nm; iss.nice = [&](Iss& s, Commit& c, uint32_t i, uint32_t a, uint32_t b, uint32_t& r) { return nm.exec(s, c, i, a, b, r); };
  Elf e; uint32_t tohost = 0;
  if (!e.open(elf)) { printf("打不开 %s\n", elf.c_str()); return 2; }
  e.load(iss.ram, iss.ram_mask); e.sym("tohost", tohost);
  iss.pc = 0x8000F000;
  if (!boot) { uint32_t en = e.entry(); uint32_t hi = (en + 0x800) & 0xfffff000; uint32_t code[2] = {hi | 0x2b7, ((en - hi) << 20) | 0x00028067}; memcpy(&iss.ram[0xF000], code, 8); }   // lui t0; jr t0
  auto loadram = [&] { for (uint32_t i = 0; i < 4096; i++) { uint32_t w[4]; memcpy(w, &iss.ram[i * 16], 16); BANK(0)[i] = w[0]; BANK(1)[i] = w[1]; BANK(2)[i] = w[2]; BANK(3)[i] = w[3]; } }; loadram();
#ifdef TRACE
  VerilatedVcdC* tf = nullptr; if (!vcd.empty()) { ctx->traceEverOn(true); tf = new VerilatedVcdC; dut->trace(tf, 99); tf->open(vcd.c_str()); }
#endif
  std::deque<uint8_t> rx; if (!rxf.empty()) { FILE* f = fopen(rxf.c_str(), "rb"); int c; while (f && (c = fgetc(f)) != EOF) rx.push_back(c); if (f) fclose(f); }
  dut->clk = dut->clk_m = 0; dut->rst = 1; dut->uart_rxd = 1; dut->btn = 0; dut->sw = 0;
  uint64_t cyc = 0, ninst = 0, last = 0, t = 0; int code = -1; int tail = 0; bool fail = false;
  int txs = 0, txc = 0; uint8_t txb = 0; int rxs = 0, rxc = 4000; uint16_t rxsh = 0; uint64_t hist[ISSUE_W + 1]{};
  std::deque<std::string> log; bool inject[32]{}; std::deque<uint32_t> recent;                 // 最近 8 个 store 的地址：结束时可能还在写缓冲里
  auto err = [&](const std::string& m) { if (!fail) { for (auto& l : log) printf("%s\n", l.c_str()); printf("周期 %llu：%s\n", (unsigned long long)cyc, m.c_str()); } fail = true; };
  char b[400];
  const int TW = 1 + 32 + 32 + 1 + 5 + 32 + 1 + 1 + 32 + 32 + 4;
  while (!fail && tail < 200) {
    if (cyc == 5) { loadram(); if (getenv("BOOTTEST")) for (int i = 0xF00; i < 0xF00 + 60; i++) for (int k = 0; k < 4; k++) (k == 0 ? BANK(0) : k == 1 ? BANK(1) : k == 2 ? BANK(2) : BANK(3))[i] = 0xDEAD0000u + i; }  /* 测开机拷贝：下载程序那一段先填乱码 */                       // 复位结束才算数：复位以后再有垃圾写进 RAM，结束时的比对会抓到
    dut->rst = cyc < 5; dut->clk = dut->clk_m = 1; dut->eval();
#ifdef TRACE
    if (tf) tf->dump(t++);
#endif
    dut->clk = dut->clk_m = 0; dut->eval();
#ifdef TRACE
    if (tf) tf->dump(t++);
#endif
    cyc++;
    if (cyc <= 6) continue;
    // ---- 串口模型 ----
    if (txs == 0) { if (!dut->uart_txd) { txs = 1; txc = BIT + BIT / 2; } }
    else if (--txc == 0) { txc = BIT; if (txs <= 8) { txb = txb >> 1 | (dut->uart_txd ? 0x80 : 0); txs++; } else { if (!dut->uart_txd) err("串口停止位不对"); if (!quiet) { putchar(txb); fflush(stdout); } expect.push_back(txb); txs = 0; } }
    if (rxs == 0) { if (rxc) rxc--; else if (!rx.empty()) { rxsh = 0x200 | rx.front() << 1; rx.pop_front(); rxs = 10; rxc = BIT; dut->uart_rxd = 0; } }
    else if (--rxc == 0) { rxsh >>= 1; if (--rxs) { dut->uart_rxd = rxsh & 1; rxc = BIT; } else { dut->uart_rxd = 1; rxc = 1; } }
    // ---- 提交比对 ----
    Bits tr{(const uint32_t*)&dut->trc}; int nc = 0;
    for (int i = 0; i < ISSUE_W && !fail; i++) {
      int o = i * TW; uint32_t mask = tr.get(o, 4), wdata = tr.get(o + 4, 32), addr = tr.get(o + 36, 32), st = tr.get(o + 68, 1), pend = tr.get(o + 69, 1), data = tr.get(o + 70, 32), rd = tr.get(o + 102, 5), we = tr.get(o + 107, 1), insn = tr.get(o + 108, 32), pc = tr.get(o + 140, 32), v = tr.get(o + 172, 1);
      if (!v) continue; nc++; ninst++; last = cyc;
      if (nocheck) { if (st && addr == tohost && wdata && tohost) code = wdata; continue; }
      Commit c = iss.step();
      snprintf(b, sizeof b, "  %llu [%d] pc=%08x insn=%08x %s x%u=%08x %s", (unsigned long long)cyc, i, pc, insn, we ? "写" : "  ", rd, data, st ? "store" : ""); log.push_back(b); if (log.size() > 24) log.pop_front();
      if (we && (int)rd == watch) printf("%s\n", b);
      if (c.trap) { snprintf(b, sizeof b, "参考模型在 pc=%08x 发生异常 %u，RTL 却提交了 pc=%08x", c.pc, c.cause, pc); err(b); break; }
      if (c.pc != pc || c.insn != insn) { snprintf(b, sizeof b, "pc 不同：参考 %08x/%08x，RTL %08x/%08x", c.pc, c.insn, pc, insn); err(b); break; }
      if (c.rd_we != we || (we && c.rd != rd)) { snprintf(b, sizeof b, "pc=%08x 写寄存器不同：参考 we=%d x%u，RTL we=%d x%u", pc, c.rd_we, c.rd, we, rd); err(b); break; }
      if (we && pend) inject[rd] = c.nondet || (c.load && c.mmio);
      if (we && !pend) { if (c.nondet) iss.x[rd] = data; else if (c.rd_data != data) { snprintf(b, sizeof b, "pc=%08x x%u 不同：参考 %08x，RTL %08x", pc, rd, c.rd_data, data); err(b); break; } }
      if (c.load && c.addr != addr) { snprintf(b, sizeof b, "pc=%08x load 地址不同：参考 %08x，RTL %08x", pc, c.addr, addr); err(b); break; }
      if (c.store != (bool)st) { err("store 标志不同"); break; }
      if (st) { recent.push_back(addr & ~3u); if (recent.size() > 8) recent.pop_front(); uint32_t m = 0; for (int k = 0; k < 4; k++) if (mask >> k & 1) m |= 0xffu << 8 * k;
        if (c.addr != addr || c.wmask != mask || ((c.wdata ^ wdata) & m)) { snprintf(b, sizeof b, "pc=%08x store 不同：参考 [%08x]=%08x/%x，RTL [%08x]=%08x/%x", pc, c.addr, c.wdata, c.wmask, addr, wdata, mask); err(b); break; }
        if (tohost && addr == tohost && wdata) code = wdata; }
    }
    if (!nocheck && dut->trc_lwb && !fail) { uint32_t rd = dut->trc_lwb_rd, d = dut->trc_lwb_data; 
      // 外设读和 NICE 的周期数：拿硬件的值；其余必须和参考模型一致
      if (inject[rd]) { iss.x[rd] = d; inject[rd] = false; }
      else if (iss.x[rd] != d) { { snprintf(b, sizeof b, "长指令写回不同：x%u 参考 %08x，RTL %08x", rd, iss.x[rd], d); err(b); } } }
    if (!nocheck && dut->trc_trap && !fail) { last = cyc; uint32_t ca = dut->trc_trap_cause, pc = dut->trc_trap_pc;
      if (ca & 32) { if (iss.pc != pc) { snprintf(b, sizeof b, "中断位置不同：参考 pc=%08x，RTL %08x", iss.pc, pc); err(b); } else iss.take_interrupt(0x80000000u | (ca & 31)); snprintf(b, sizeof b, "  %llu 中断 %u pc=%08x", (unsigned long long)cyc, ca & 31, pc); }
      else { Commit c = iss.step(); if (!c.trap || c.cause != ca || c.pc != pc) { snprintf(b, sizeof b, "异常不同：参考 trap=%d cause=%u pc=%08x，RTL cause=%u pc=%08x", c.trap, c.cause, c.pc, ca, pc); err(b); } snprintf(b, sizeof b, "  %llu 异常 %u pc=%08x", (unsigned long long)cyc, ca, pc); }
      log.push_back(b); if (stopff && ca == 1) err("取指地址越界"); }
    hist[nc]++;
    if (code >= 0) tail++;
    if (cyc - last > 200000) err("20 万拍没有提交指令，卡死了");
    if (cyc > maxc) { if (rx.empty() && maxc) { err("超过周期上限"); } }
  }
  if (!fail && !nocheck) for (uint32_t i = 0; i < 4096 && !fail; i++) { uint32_t w[4] = {BANK(0)[i], BANK(1)[i], BANK(2)[i], BANK(3)[i]}; for (int k = 0; k < 4; k++) { uint32_t r; memcpy(&r, &iss.ram[i * 16 + k * 4], 4); uint32_t ra = 0x80000000u + i * 16 + k * 4; if (r != w[k] && std::find(recent.begin(), recent.end(), ra) == recent.end()) { snprintf(b, sizeof b, "结束后 RAM 不同：[%08x] 参考 %08x，RTL %08x", ra, r, w[k]); err(b); break; } } }
#ifdef TRACE
  if (tf) tf->close();
#endif
  if (!quiet || fail || stat) printf("\n%s  tohost=0x%x  周期 %llu  指令 %llu  IPC %.3f\n", fail ? "FAIL" : code == 1 ? "PASS" : "FAIL(程序报错)", code, (unsigned long long)cyc, (unsigned long long)ninst, double(ninst) / cyc);
  if (stat) { printf("每拍提交条数："); for (int i = 0; i <= ISSUE_W; i++) printf(" %d:%.1f%%", i, 100.0 * hist[i] / cyc); puts(""); }
  dut->final();
  return fail || code != 1;
}
