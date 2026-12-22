// 指令集参考模型：RV32IM_Zicsr_Zifencei_Zba_Zbb_Zbs，M 模式 + U 模式的最小子集不做，只有 M 模式。
// RTL 仿真时每提交一条指令，就让它走一步，逐项比较。
#pragma once
#include <cstdint>
#include <cstring>
#include <vector>
#include <string>
#include <cstdio>
#include <functional>

struct Commit {
  uint32_t pc = 0, insn = 0, npc = 0;
  bool     rd_we = false;  uint8_t rd = 0;  uint32_t rd_data = 0;
  bool     load = false, store = false, mmio = false;
  uint32_t addr = 0, wdata = 0;  uint8_t wmask = 0;
  bool     trap = false;   uint32_t cause = 0, tval = 0;
  bool     nondet = false;          // 读 mcycle / mip 之类，结果由硬件时序决定
};

struct Iss {
  static constexpr uint32_t RAM_BASE = 0x80000000u;
  std::vector<uint8_t> ram;
  uint32_t ram_mask;
  uint32_t x[32]{};
  uint32_t pc = RAM_BASE;
  uint64_t instret = 0;
  // CSR
  uint32_t mstatus = 0x1800, mie = 0, mtvec = 0, mscratch = 0, mepc = 0, mcause = 0, mtval = 0, mcountinhibit = 0;
  bool     pending_int = false; uint32_t int_cause = 0;
  // NICE 协处理器的行为模型（custom-0 / custom-1）。返回 rd 的值
  std::function<bool(Iss&, Commit&, uint32_t insn, uint32_t a, uint32_t b, uint32_t& rd)> nice;

  explicit Iss(uint32_t bytes) : ram(bytes, 0), ram_mask(bytes - 1) {}

  bool in_ram(uint32_t a) const { return (a & ~ram_mask) == RAM_BASE; }
  uint32_t rd32(uint32_t a) const { uint32_t v; std::memcpy(&v, &ram[a & ram_mask & ~3u], 4); return v; }
  void wr(uint32_t a, uint32_t d, int n) { std::memcpy(&ram[a & ram_mask], &d, n); }

  static uint32_t clz(uint32_t v) { return v ? __builtin_clz(v) : 32; }
  static uint32_t ctz(uint32_t v) { return v ? __builtin_ctz(v) : 32; }
  static uint32_t rol(uint32_t v, int s) { s &= 31; return s ? (v << s) | (v >> (32 - s)) : v; }

  // CSR 读；ok=false 表示不存在
  uint32_t csr_read(uint32_t n, bool& ok, bool& nondet) {
    ok = true; nondet = false;
    switch (n) {
      case 0x300: return mstatus;
      case 0x301: return 0x40001102u;                 // misa: RV32 I M B(1)
      case 0x304: return mie;
      case 0x305: return mtvec;
      case 0x310: return 0;                           // mstatush
      case 0x320: return mcountinhibit;
      case 0x340: return mscratch;
      case 0x341: return mepc;
      case 0x342: return mcause;
      case 0x343: return mtval;
      case 0x344: nondet = true; return 0;            // mip
      case 0xB00: case 0xB80: case 0xC00: case 0xC80:
      case 0xC01: case 0xC81: nondet = true; return 0;
      case 0xB02: case 0xC02: nondet = mcountinhibit & 4; return (uint32_t)instret;
      case 0xB82: case 0xC82: nondet = mcountinhibit & 4; return (uint32_t)(instret >> 32);
      case 0xF11: case 0xF12: case 0xF13: case 0xF14: case 0xF15: return 0;
    }
    // 性能事件计数器：0xB03..0xB06 实现，其余 mhpm 读 0
    if (n >= 0xB03 && n <= 0xB06) { nondet = true; return 0; }
    if (n >= 0xB83 && n <= 0xB86) { nondet = true; return 0; }
    if ((n >= 0xB07 && n <= 0xB1F) || (n >= 0xB87 && n <= 0xB9F) || (n >= 0x323 && n <= 0x33F)) return 0;
    ok = false; return 0;
  }
  bool csr_write(uint32_t n, uint32_t v) {
    switch (n) {
      case 0x300: mstatus = 0x1800 | (v & 0x88); return true;
      case 0x301: case 0x310: case 0x344: return true;
      case 0x304: mie = v & 0x888; return true;
      case 0x305: mtvec = v & ~2u; return true;
      case 0x320: mcountinhibit = v & 0x5; return true;
      case 0x340: mscratch = v; return true;
      case 0x341: mepc = v & ~3u; return true;
      case 0x342: mcause = v & 0x8000001fu; return true;
      case 0x343: mtval = v; return true;
      case 0xB00: case 0xB80: return true;
      case 0xB02: instret = (instret & ~0xffffffffull) | v; instret_wr = true; return true;
      case 0xB82: instret = (instret & 0xffffffffull) | ((uint64_t)v << 32); instret_wr = true; return true;
    }
    if ((n >= 0xB03 && n <= 0xB1F) || (n >= 0xB83 && n <= 0xB9F) || (n >= 0x323 && n <= 0x33F)) return true;
    return false;
  }
  bool instret_wr = false;

  void do_trap(Commit& c, uint32_t cause, uint32_t tval) {
    c.trap = true; c.cause = cause; c.tval = tval; c.rd_we = false; c.load = c.store = false;
    mepc = c.pc; mcause = cause; mtval = tval;
    mstatus = 0x1800 | ((mstatus & 8) ? 0x80 : 0);
    uint32_t base = mtvec & ~3u;
    c.npc = ((mtvec & 1) && (cause >> 31)) ? base + 4 * (cause & 31) : base;
    pc = c.npc;
  }

  // 走一步。中断由外面（硬件）通知：先调 take_interrupt
  void take_interrupt(uint32_t cause) { Commit c; c.pc = pc; do_trap(c, cause, 0); }

  Commit step() {
    Commit c; c.pc = pc; instret_wr = false;
    if (!in_ram(pc)) { do_trap(c, 1, pc); return c; }
    uint32_t i = rd32(pc); c.insn = i;
    uint32_t op = i & 0x7f, rd = (i >> 7) & 31, f3 = (i >> 12) & 7, rs1 = (i >> 15) & 31, rs2 = (i >> 20) & 31, f7 = i >> 25;
    uint32_t a = x[rs1], b = x[rs2], r = 0; bool we = false, ill = false;
    int32_t immI = (int32_t)i >> 20;
    int32_t immS = ((int32_t)(i & 0xfe000000) >> 20) | ((i >> 7) & 0x1f);
    int32_t immB = ((int32_t)(i & 0x80000000) >> 19) | ((i & 0x80) << 4) | ((i >> 20) & 0x7e0) | ((i >> 7) & 0x1e);
    int32_t immJ = ((int32_t)(i & 0x80000000) >> 11) | (i & 0xff000) | ((i >> 9) & 0x800) | ((i >> 20) & 0x7fe);
    uint32_t npc = pc + 4;
    switch (op) {
      case 0x37: r = i & 0xfffff000; we = true; break;
      case 0x17: r = pc + (i & 0xfffff000); we = true; break;
      case 0x6f: r = pc + 4; we = true; npc = pc + immJ; break;
      case 0x67: if (f3) ill = true; else { r = pc + 4; we = true; npc = (a + immI) & ~1u; } break;
      case 0x63: {
        bool t = false;
        switch (f3) { case 0: t = a == b; break; case 1: t = a != b; break;
          case 4: t = (int32_t)a < (int32_t)b; break; case 5: t = (int32_t)a >= (int32_t)b; break;
          case 6: t = a < b; break; case 7: t = a >= b; break; default: ill = true; }
        if (t) npc = pc + immB; break; }
      case 0x03: {
        uint32_t ad = a + immI; int n = 1 << (f3 & 3);
        if (f3 == 3 || f3 >= 6) { ill = true; break; }
        if (ad & (n - 1)) { do_trap(c, 4, ad); return c; }
        c.load = true; c.addr = ad; c.mmio = !in_ram(ad);
        uint32_t w = c.mmio ? 0 : rd32(ad) >> (8 * (ad & 3));
        switch (f3) { case 0: r = (int8_t)w; break; case 1: r = (int16_t)w; break; case 2: r = w; break; case 4: r = w & 0xff; break; case 5: r = w & 0xffff; break; }
        we = true; break; }
      case 0x23: {
        uint32_t ad = a + immS; int n = 1 << f3;
        if (f3 > 2) { ill = true; break; }
        if (ad & (n - 1)) { do_trap(c, 6, ad); return c; }
        c.store = true; c.addr = ad; c.mmio = !in_ram(ad); c.wmask = ((1 << n) - 1) << (ad & 3);
        c.wdata = n == 1 ? (b & 0xff) * 0x01010101u : n == 2 ? (b & 0xffff) * 0x10001u : b;
        if (!c.mmio) wr(ad, b, n); break; }
      case 0x13: {
        uint32_t s = rs2; uint32_t im = immI;
        switch (f3) {
          case 0: r = a + im; break; case 2: r = (int32_t)a < (int32_t)im; break; case 3: r = a < im; break;
          case 4: r = a ^ im; break; case 6: r = a | im; break; case 7: r = a & im; break;
          case 1:
            if (f7 == 0) r = a << s; else if (f7 == 0x14) r = a | (1u << s); else if (f7 == 0x24) r = a & ~(1u << s);
            else if (f7 == 0x34) r = a ^ (1u << s);
            else if (f7 == 0x30 && s == 0) r = clz(a); else if (f7 == 0x30 && s == 1) r = ctz(a);
            else if (f7 == 0x30 && s == 2) r = __builtin_popcount(a); else if (f7 == 0x30 && s == 4) r = (int8_t)a;
            else if (f7 == 0x30 && s == 5) r = (int16_t)a; else ill = true; break;
          case 5:
            if (f7 == 0) r = a >> s; else if (f7 == 0x20) r = (int32_t)a >> s; else if (f7 == 0x24) r = (a >> s) & 1;
            else if (f7 == 0x30) r = rol(a, 32 - s);
            else if (f7 == 0x14 && s == 7) { r = 0; for (int k = 0; k < 4; k++) if ((a >> (8 * k)) & 0xff) r |= 0xffu << (8 * k); }
            else if (f7 == 0x34 && s == 24) r = __builtin_bswap32(a); else ill = true; break;
        } we = true; break; }
      case 0x33: {
        uint32_t s = b & 31; we = true;
        if (f7 == 1) {
          switch (f3) {
            case 0: r = a * b; break; case 1: r = ((int64_t)(int32_t)a * (int32_t)b) >> 32; break;
            case 2: r = ((int64_t)(int32_t)a * (uint64_t)b) >> 32; break; case 3: r = ((uint64_t)a * b) >> 32; break;
            case 4: r = b == 0 ? ~0u : (a == 0x80000000u && b == ~0u) ? a : (uint32_t)((int32_t)a / (int32_t)b); break;
            case 5: r = b == 0 ? ~0u : a / b; break;
            case 6: r = b == 0 ? a : (a == 0x80000000u && b == ~0u) ? 0 : (uint32_t)((int32_t)a % (int32_t)b); break;
            case 7: r = b == 0 ? a : a % b; break; }
          break; }
        switch ((f7 << 3) | f3) {
          case 0x000: r = a + b; break; case 0x100: r = a - b; break; case 0x001: r = a << s; break;
          case 0x002: r = (int32_t)a < (int32_t)b; break; case 0x003: r = a < b; break; case 0x004: r = a ^ b; break;
          case 0x005: r = a >> s; break; case 0x105: r = (int32_t)a >> s; break; case 0x006: r = a | b; break; case 0x007: r = a & b; break;
          case 0x082: r = (a << 1) + b; break; case 0x084: r = (a << 2) + b; break; case 0x086: r = (a << 3) + b; break; // sh?add
          case 0x104: r = ~(a ^ b); break; case 0x106: r = a | ~b; break; case 0x107: r = a & ~b; break;             // xnor orn andn
          case 0x02c: r = (int32_t)a < (int32_t)b ? a : b; break; case 0x02d: r = a < b ? a : b; break;              // min minu
          case 0x02e: r = (int32_t)a > (int32_t)b ? a : b; break; case 0x02f: r = a > b ? a : b; break;              // max maxu
          case 0x181: r = rol(a, s); break; case 0x185: r = rol(a, 32 - s); break;
          case 0x0a1: r = a | (1u << s); break; case 0x121: r = a & ~(1u << s); break; case 0x1a1: r = a ^ (1u << s); break; case 0x125: r = (a >> s) & 1; break;
          case 0x024: if (rs2) ill = true; else r = a & 0xffff; break;                                               // zext.h
          default: ill = true; }
        break; }
      case 0x0f: if (f3 > 1) ill = true; break;                       // fence / fence.i
      case 0x0b: case 0x2b:
        if (nice) { uint32_t v = 0; if (nice(*this, c, i, (i >> 13 & 1) ? a : 0, (i >> 12 & 1) ? b : 0, v)) { we = (i >> 14) & 1; r = v; } else ill = true; } else ill = true; break;
      case 0x73:
        if (f3 == 0) {
          if (i == 0x00000073) { do_trap(c, 11, 0); return c; }
          if (i == 0x00100073) { do_trap(c, 3, pc); return c; }
          if (i == 0x30200073) { npc = mepc; mstatus = 0x1800 | ((mstatus & 0x80) ? 8 : 0) | 0x80; break; }
          if (i == 0x10500073) break;                                  // wfi 当 nop
          ill = true; break; }
        if (f3 == 4) { ill = true; break; }
        { uint32_t n = i >> 20; bool ok; uint32_t old = csr_read(n, ok, c.nondet);
          uint32_t src = (f3 & 4) ? rs1 : a; bool wen = (f3 & 3) == 1 || rs1 != 0;
          if (!ok || (wen && (n >> 10) == 3)) { ill = true; c.nondet = false; break; }
          r = old; we = true;
          if (wen) csr_write(n, (f3 & 3) == 1 ? src : (f3 & 3) == 2 ? old | src : old & ~src); }
        break;
      default: ill = true;
    }
    if (ill) { c.nondet = false; do_trap(c, 2, i); return c; }
    if (npc & 3) { do_trap(c, 0, npc); return c; }
    if (we && rd) { x[rd] = r; c.rd_we = true; c.rd = rd; c.rd_data = r; }
    if (!instret_wr) { if (!(mcountinhibit & 4)) instret++; }
    c.npc = npc; pc = npc;
    return c;
  }
};

// ---------- ELF 加载（只看 32 位小端的 PT_LOAD）----------
struct Elf {
  std::vector<uint8_t> f;
  template <class T> T g(uint32_t o) const { T v; std::memcpy(&v, &f[o], sizeof v); return v; }
  bool open(const std::string& p) {
    FILE* h = fopen(p.c_str(), "rb"); if (!h) return false;
    fseek(h, 0, SEEK_END); f.resize(ftell(h)); fseek(h, 0, SEEK_SET);
    bool ok = fread(f.data(), 1, f.size(), h) == f.size(); fclose(h);
    return ok && f.size() > 52 && !std::memcmp(f.data(), "\x7f" "ELF", 4) && f[4] == 1;
  }
  uint32_t entry() const { return g<uint32_t>(24); }
  void load(std::vector<uint8_t>& ram, uint32_t mask) const {
    uint32_t po = g<uint32_t>(28); int n = g<uint16_t>(44), sz = g<uint16_t>(42);
    for (int k = 0; k < n; k++) { uint32_t o = po + k * sz; if (g<uint32_t>(o) != 1) continue;
      uint32_t off = g<uint32_t>(o + 4), pa = g<uint32_t>(o + 12), fs = g<uint32_t>(o + 16);
      for (uint32_t j = 0; j < fs; j++) ram[(pa + j) & mask] = f[off + j]; }
  }
  bool sym(const char* name, uint32_t& v) const {
    uint32_t so = g<uint32_t>(32); int n = g<uint16_t>(48), sz = g<uint16_t>(46);
    for (int k = 0; k < n; k++) { uint32_t o = so + k * sz; if (g<uint32_t>(o + 4) != 2) continue;
      uint32_t off = g<uint32_t>(o + 16), len = g<uint32_t>(o + 20), lk = g<uint32_t>(o + 24);
      uint32_t str = g<uint32_t>(so + lk * sz + 16);
      for (uint32_t j = 0; j < len; j += 16) if (!strcmp((const char*)&f[str + g<uint32_t>(off + j)], name)) { v = g<uint32_t>(off + j + 4); return true; } }
    return false;
  }
};
