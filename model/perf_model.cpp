// 架构选型用的性能模型：参考模型产生指令流，按不同的流水线结构算周期数。
// 用法：perf_model <coremark.elf> <迭代次数>
#include "iss.h"
#include <algorithm>
#include <array>
struct Op { uint32_t pc, npc; uint8_t rd, rs1, rs2; uint8_t k; bool late_b; int imm; };   // k: 0 alu 1 load 2 store 3 mul 4 div 5 br 6 jal 7 jalr 8 sys
enum { ALU, LOAD, STORE, MUL, DIV, BR, JAL, JALR, SYS };

struct Bp {                                  // BTB + 方向预测 + 返回地址栈
  int kind, lg; std::vector<int8_t> bim, gsh, cho; std::vector<int8_t> t[4]; std::vector<uint16_t> tg[4]; std::vector<int8_t> tu[4];
  uint32_t h = 0; std::vector<uint32_t> ras; std::vector<std::pair<uint32_t, uint32_t>> btb; uint64_t br = 0, miss = 0; int hl;
  Bp(int kind, int lg, int nbtb, int hl) : kind(kind), lg(lg), bim(1 << lg, 1), gsh(1 << lg, 1), cho(1 << lg, 1), btb(nbtb, {0, 0}), hl(hl) {
    for (int i = 0; i < 4; i++) { t[i].assign(1 << (lg - 2), 0); tg[i].assign(1 << (lg - 2), 0); tu[i].assign(1 << (lg - 2), 0); } }
  static void upd(int8_t& c, bool t, int hi) { if (t) { if (c < hi) c++; } else if (c > (hi == 3 ? 0 : -hi - 1)) c--; }
  // 返回是否预测正确
  bool run(const Op& o) {
    bool taken = o.npc != o.pc + 4, ok = true; uint32_t p = o.pc >> 2, m = (1 << lg) - 1;
    auto& e = btb[p & (btb.size() - 1)]; bool hit = e.first == o.pc && e.second == o.npc;
    if (o.k == BR) {
      br++; bool pr; uint32_t gi = (p ^ (h & ((1u << hl) - 1))) & m;
      if (kind == 0) { int8_t& c = bim[p & m]; pr = c >= 2; upd(c, taken, 3); }
      else if (kind == 1) { int8_t& c = gsh[gi]; pr = c >= 2; upd(c, taken, 3); }
      else if (kind == 2) { int8_t &c = gsh[gi], &b = bim[p & m], &s = cho[p & m]; bool pg = c >= 2, pb = b >= 2; pr = s >= 2 ? pg : pb;
        if (pg != pb) upd(s, pg == taken, 3); upd(c, taken, 3); upd(b, taken, 3); }
      else { static const int L[4] = {4, 8, 16, 30}; int prov = -1, idx[4]; uint16_t tag[4]; uint32_t tm = (1 << (lg - 2)) - 1;
        for (int i = 0; i < 4; i++) { uint32_t hh = L[i] >= 32 ? h : h & ((1u << L[i]) - 1), f = 0, g = 0; for (uint32_t z = hh; z; z >>= (lg - 2)) f ^= z; for (uint32_t z = hh; z; z >>= 7) g ^= z;
          idx[i] = (p ^ (p >> (lg - 2)) ^ f) & tm; tag[i] = (p ^ (p >> 8) ^ (g << 1)) & 0xff; if (tg[i][idx[i]] == tag[i]) prov = i; }
        int8_t& b = bim[p & m]; pr = prov >= 0 ? t[prov][idx[prov]] >= 0 : b >= 2;
        bool alt = b >= 2; for (int i = 0; i < prov; i++) if (tg[i][idx[i]] == tag[i]) alt = t[i][idx[i]] >= 0;
        if (prov >= 0) { { int8_t& q = t[prov][idx[prov]]; if (taken) { if (q < 3) q++; } else if (q > -4) q--; } if (alt != pr) { int8_t& u = tu[prov][idx[prov]]; if (pr == taken) { if (u < 3) u++; } else if (u) u--; } } else upd(b, taken, 3);
        if (pr != taken) { bool done = false; for (int i = prov + 1; i < 4 && !done; i++) if (tu[i][idx[i]] == 0) { tg[i][idx[i]] = tag[i]; t[i][idx[i]] = taken ? 0 : -1; done = true; }
          if (!done) for (int i = prov + 1; i < 4; i++) if (tu[i][idx[i]]) tu[i][idx[i]]--; } }
      h = h << 1 | taken; ok = pr == taken && (!taken || hit); if (!ok) miss++;
    } else if (o.k == JAL) { ok = true; if (o.rd == 1) ras.push_back(o.pc + 4); }
    else if (o.k == JALR) { if (o.rd == 0 && o.rs1 == 1) { ok = !ras.empty() && ras.back() == o.npc; if (!ras.empty()) ras.pop_back(); } else { ok = hit; if (o.rd == 1) ras.push_back(o.pc + 4); } if (!ok) miss++; }
    if (taken) e = {o.pc, o.npc};
    return ok;
  }
};
struct Cfg { const char* name; int w; bool late; int fw; bool align; int tkb; int pen; int mem; int mul_lat; int nbr; int bp; int lg; int hl; bool ooo; int rob; int alus; bool st_late; };

struct Tage {                                // 和 RTL 一致：nt 张表，每张 4 个 bank x 2^lg 项
  int nt, lg, tb; std::vector<int> L; std::vector<int8_t> base; struct E { uint16_t tag; int8_t c; uint8_t u; }; std::vector<std::vector<E>> t; uint64_t h = 0; int lgb; uint32_t tick = 0;
  Tage(std::vector<int> l, int lg, int tb, int lgb) : nt(l.size()), lg(lg), tb(tb), L(l), base(1 << (lgb + 2), 1), t(l.size(), std::vector<E>(1 << (lg + 2), E{0, 0, 0})), lgb(lgb) {}
  static uint32_t fold(uint64_t h, int l, int w) { if (l < 64) h &= (1ull << l) - 1; uint32_t r = 0; while (h) { r ^= h & ((1u << w) - 1); h >>= w; } return r; }
  uint32_t ix(int i, uint32_t pc) { uint32_t b = pc >> 4; return ((((b ^ (b >> (lg - i))) ^ fold(h, L[i], lg)) & ((1 << lg) - 1)) << 2) | (pc >> 2 & 3); }
  uint16_t tg(int i, uint32_t pc) { uint32_t b = pc >> 4; return (b ^ fold(h, L[i], tb) ^ (fold(h, L[i], tb - 1) << 1)) & ((1 << tb) - 1); }
  bool br(uint32_t pc, bool taken) {
    int prov = -1; uint32_t id[8]; uint16_t tag[8]; bool alt; int8_t& b = base[(pc >> 2) & (base.size() - 1)]; bool pr = b >= 2; alt = pr;
    for (int i = 0; i < nt; i++) { id[i] = ix(i, pc); tag[i] = tg(i, pc); if (t[i][id[i]].tag == tag[i] && t[i][id[i]].u != 9) { alt = pr; prov = i; pr = t[i][id[i]].c >= 0; } }
    if (prov >= 0) { E& e = t[prov][id[prov]]; if (taken) { if (e.c < 3) e.c++; } else if (e.c > -4) e.c--; if (alt != pr) e.u = pr == taken; } else { if (taken) { if (b < 3) b++; } else if (b) b--; }
    if (pr != taken) { bool d = false; for (int i = prov + 1; i < nt && !d; i++) if (!t[i][id[i]].u) { t[i][id[i]] = E{tag[i], int8_t(taken ? 0 : -1), 0}; d = true; }
      if (!d) for (int i = prov + 1; i < nt; i++) t[i][id[i]].u = 0; }
    return pr;
  }
  void push(uint32_t pc, uint32_t tgt) { h = (h << 2) ^ ((pc >> 2) & 0x3f) ^ ((tgt >> 3) & 0x1f); }
};
struct Fe { int nlp; std::vector<int> L; int lg, tb; int fw; int buf; };       // 真实前端的参数
static uint64_t run(const std::vector<Op>& tr, const Cfg& c, uint64_t* br, uint64_t* ms, const Fe* fe = nullptr) {
  Tage tage(fe ? fe->L : std::vector<int>{4}, fe ? fe->lg : 4, fe ? fe->tb : 8, 9); std::vector<std::pair<uint32_t, uint32_t>> nlp(fe ? fe->nlp : 1, {0, 0}); uint32_t gst = tr[0].pc; uint64_t nlpm = 0;
  Bp bp(c.bp, c.lg, 512, c.hl);
  uint64_t r[32]{}; uint64_t cyc = 0; int used = 0, um = 0, ux = 0, ub = 0;      // 当前周期已用的发射口
  uint64_t fcyc = 0; int fcnt = 0; uint32_t fblk = ~0u; bool newgrp = true; std::vector<uint64_t> buf(16, 0); size_t bi = 0; uint64_t busy_div = 0;
  std::vector<uint64_t> rob(std::max(c.rob, 1), 0); uint64_t cc = 0; int cu = 0; std::vector<std::array<uint8_t, 4>> fu(1 << 16); std::vector<uint64_t> fut(1 << 16, 0);
  const Op* m1 = nullptr; uint64_t disp = 0; int du = 0; size_t n = 0; uint64_t st_ready = 0, half = 0, hb = 0, hm = 0;
  auto slot = [&](uint64_t t) -> std::array<uint8_t, 4>& { size_t i = t & 0xffff; if (fut[i] != t) { fut[i] = t; fu[i] = {0, 0, 0, 0}; } return fu[i]; };
  for (const Op& o : tr) {
    if (&o - tr.data() == (long)tr.size() / 2) { half = cyc; hb = bp.br; hm = bp.miss; }
    // 取指：每拍一个块；对齐取指时跨块要多一拍；取指缓冲 16 条
    uint32_t blk = o.pc / (4 * c.fw);
    if (newgrp || fcnt >= c.fw || (c.align && blk != fblk)) { if (!newgrp) fcyc++; fcnt = 0; fblk = blk; newgrp = false; }
    uint64_t oldest = buf[bi % 16]; if (fcyc < oldest) fcyc = oldest;             // 缓冲满就等最老的发射
    fcnt++; bool taken = o.npc != o.pc + 4, ok; int extra = 0;
    if (!fe) ok = bp.run(o);
    else { if (fcnt == 1) gst = o.pc; ok = true; bool pt = taken;
      if (o.k == BR) { bp.br++; pt = tage.br(o.pc, taken); ok = pt == taken; if (!ok) bp.miss++; }
      else if (o.k == JALR) { if (o.rd == 0 && o.rs1 == 1) { ok = !bp.ras.empty() && bp.ras.back() == o.npc; if (!bp.ras.empty()) bp.ras.pop_back(); } else { auto& e = nlp[(gst >> 2) & (nlp.size() - 1)]; ok = e.first == gst && e.second == o.npc; } }
      if ((o.k == JAL || o.k == JALR) && o.rd == 1) bp.ras.push_back(o.pc + 4);
      if (pt || fcnt == c.fw) { auto& e = nlp[(gst >> 2) & (nlp.size() - 1)]; uint32_t seq = gst + 4 * c.fw, pn = e.first == gst ? e.second : seq, rn = pt ? (taken ? o.npc : 1) : seq; if (pn != rn) { nlpm++; if (ok) extra = 2; } if (pt && taken) e = {gst, rn}; else if (e.first == gst) e.first = 0; }
      if (taken) tage.push(o.pc, o.npc); }
    uint64_t avail = fcyc + 1, issue, resolve;
    if (!c.ooo) {
      if (avail > cyc) { cyc = avail; used = um = ux = ub = 0; }
      bool mem = o.k == LOAD || o.k == STORE, br = o.k == BR || o.k == JAL || o.k == JALR; bool lateable = c.late && (o.k == ALU || o.k == BR);
      for (;;) {
        bool mb = false;                        // mem == 3：只有基址相同、偏移合适的才能成对
        if (mem && c.mem == 3) { if (um >= 2) mb = true; else if (um == 1) { int d = std::abs(o.imm - m1->imm); bool sb = o.rs1 == m1->rs1;
          mb = o.k == LOAD ? (m1->k == LOAD ? !(sb && d <= 12) : !(sb && d >= 4)) : m1->k == STORE; } }
        bool fit = used < c.w && !mb && !(mem && c.mem < 3 && um >= c.mem) && !((o.k == MUL || o.k == DIV) && ux) && !(br && ub >= c.nbr) && !(o.k == SYS && used) && cyc >= busy_div;
        uint64_t need1 = cyc, need2 = cyc; if (lateable) need1 = need2 = cyc + 2; if (o.k == STORE && c.st_late) need2 = cyc + 2;
        if (fit && r[o.rs1] <= need1 && r[o.rs2] <= need2) break;
        cyc++; used = um = ux = ub = 0;
      }
      issue = cyc; used++; if (mem && !um) m1 = &o; um += mem; ux += o.k == MUL || o.k == DIV; ub += br;
      bool late = lateable && (r[o.rs1] > cyc || r[o.rs2] > cyc);
      uint64_t done = cyc + (o.k == LOAD ? 2 : o.k == MUL ? c.mul_lat : o.k == DIV ? 20 : 1) + (late ? 2 : 0);
      if (o.k == DIV) busy_div = done; if (o.k == SYS) { cyc += 4; used = c.w; }
      if (o.rd) r[o.rd] = done; resolve = issue + 1 + (late ? 2 : 0);
    } else {
      uint64_t d = std::max({avail + 1, disp, rob[n % c.rob]});                    // +1：重命名多一级
      if (d > disp) { disp = d; du = 0; } if (du >= c.w) { disp++; du = 0; } du++;
      uint64_t t = std::max({disp + 1, r[o.rs1], r[o.rs2]}); if (o.k == LOAD) t = std::max(t, st_ready);
      for (;; t++) { auto& s = slot(t); int g = (o.k == LOAD || o.k == STORE) ? 1 : (o.k == MUL || o.k == DIV) ? 2 : (o.k >= BR) ? 3 : 0; int lim = g == 0 ? c.alus : g == 1 ? c.mem : 1; if (s[g] < lim) { s[g]++; break; } }
      uint64_t done = t + (o.k == LOAD ? 2 : o.k == MUL ? c.mul_lat : o.k == DIV ? 20 : 1); if (o.rd) r[o.rd] = done;
      uint64_t cm = std::max(done + 1, cc); if (cm > cc) { cc = cm; cu = 0; } if (cu >= c.w) { cc++; cu = 0; } cu++; rob[n % c.rob] = cc;
      issue = disp; resolve = t + 1; cyc = std::max(cyc, cc);
    }
    buf[bi++ % 16] = issue; n++; r[0] = 0;
    if (!ok) { fcyc = resolve + c.pen; newgrp = true; fcnt = 0; }                   // 误预测：重新取指
    else if (taken) { fcyc += 1 + (fe ? extra : c.tkb); newgrp = true; }
    else if (extra) { fcyc += 1 + extra; newgrp = true; }
  }
  *br = bp.br - hb; *ms = bp.miss - hm; return cyc - half;
}
int main(int ac, char** av) {
  Iss s(256 << 10); Elf e; if (!e.open(av[1])) return 1; int it = atoi(av[2]);
  e.load(s.ram, s.ram_mask); s.pc = e.entry(); uint32_t th = 0; e.sym("tohost", th); std::vector<Op> tr; tr.reserve(1 << 20); bool on = false;
  uint32_t sa = 0, so = 0; e.sym("start_time", sa); e.sym("stop_time", so);
  for (uint64_t n = 0; n < 100000000; n++) {
    Commit k = s.step(); if (k.pc == sa) on = true; if (k.pc == so) on = false;
    if (k.nondet && k.rd_we) s.x[k.rd] = (k.insn >> 20 & 0x80) ? 0 : n;
    if (k.load && k.mmio && k.rd_we) s.x[k.rd] = k.addr == 0x10000004 ? 6 : 0;
    if (k.store && k.addr == th && k.wdata) break; if (!on) continue;
    uint32_t i = k.insn, op = i & 0x7f; Op o{k.pc, k.npc, uint8_t(i >> 7 & 31), uint8_t(i >> 15 & 31), uint8_t(i >> 20 & 31), ALU, false, op == 0x23 ? (((int32_t)(i & 0xfe000000) >> 20) | int(i >> 7 & 31)) : (int32_t)i >> 20};
    switch (op) { case 0x03: o.k = LOAD; o.rs2 = 0; break; case 0x23: o.k = STORE; o.rd = 0; break; case 0x63: o.k = BR; o.rd = 0; break;
      case 0x6f: o.k = JAL; o.rs1 = o.rs2 = 0; break; case 0x67: o.k = JALR; o.rs2 = 0; break; case 0x37: case 0x17: o.rs1 = o.rs2 = 0; break; case 0x13: o.rs2 = 0; break;
      case 0x33: if (i >> 25 == 1) o.k = (i >> 14 & 1) ? DIV : MUL; break; case 0x73: o.k = SYS; break; }
    tr.push_back(o); }
  uint64_t mix[9]{}; for (auto& o : tr) mix[o.k]++;
  printf("指令 %zu（每次迭代 %.0f） alu %.1f%% load %.1f%% store %.1f%% mul %.1f%% br %.1f%% jal %.1f%% jalr %.1f%%\n", tr.size(), double(tr.size()) / it, 100.0 * mix[0] / tr.size(), 100.0 * mix[1] / tr.size(), 100.0 * mix[2] / tr.size(), 100.0 * mix[3] / tr.size(), 100.0 * mix[5] / tr.size(), 100.0 * mix[6] / tr.size(), 100.0 * mix[7] / tr.size());
  // name            w late fw align tkb pen mem mul nbr bp lg hl  ooo rob alu stlate
  Cfg cs[] = {
    {"单发5级,双模预测",      1,0, 2,1,0,2, 1,2,1, 0,10,0,  0,0,1,0},
    {"单发5级,gshare",        1,0, 2,1,0,2, 1,2,1, 1,12,10, 0,0,1,0},
    {"双发,无晚期ALU",        2,0, 2,1,0,3, 1,3,1, 1,12,10, 0,0,2,1},
    {"双发+晚期ALU,取2",      2,1, 2,1,0,3, 1,3,1, 1,12,10, 0,0,2,1},
    {"双发+晚期ALU,取4",      2,1, 4,1,0,3, 1,3,1, 1,12,10, 0,0,2,1},
    {" 同上,锦标赛预测",      2,1, 4,1,0,3, 1,3,1, 2,12,10, 0,0,2,1},
    {" 同上,TAGE",            2,1, 4,1,0,3, 1,3,1, 3,12,0,  0,0,2,1},
    {" 同上,每拍2个分支",     2,1, 4,1,0,3, 1,3,2, 3,12,0,  0,0,2,1},
    {" 同上,跳转多1拍",       2,1, 4,1,1,3, 1,3,1, 3,12,0,  0,0,2,1},
    {" 同上,惩罚+1",          2,1, 4,1,0,4, 1,3,1, 3,12,0,  0,0,2,1},
    {"双发,2个访存口",        2,1, 4,1,0,3, 2,3,1, 3,12,0,  0,0,2,1},
    {"三发+晚期ALU,取4",      3,1, 4,1,0,3, 1,3,1, 3,12,0,  0,0,3,1},
    {"三发,2个访存口",        3,1, 4,1,0,3, 2,3,1, 3,12,0,  0,0,3,1},
    {"四发+晚期ALU",          4,1, 4,1,0,3, 2,3,2, 3,12,0,  0,0,4,1},
    {"乱序2发,ROB32",         2,0, 4,1,0,4, 1,3,1, 3,12,0,  1,32,2,0},
    {"乱序3发,ROB48",         3,0, 4,1,0,4, 1,3,1, 3,12,0,  1,48,2,0},
    {"乱序4发,ROB64,3ALU",    4,0, 4,1,0,4, 2,3,1, 3,12,0,  1,64,3,0},
    {"三发 基准",             3,1, 4,1,0,3, 1,3,1, 3,12,0,  0,0,3,1},
    {"三发 跳转多1拍",        3,1, 4,1,1,3, 1,3,1, 3,12,0,  0,0,3,1},
    {"三发 跳转多2拍",        3,1, 4,1,2,3, 1,3,1, 3,12,0,  0,0,3,1},
    {"三发 惩罚+1 跳转1",     3,1, 4,1,1,4, 1,3,1, 3,12,0,  0,0,3,1},
    {"三发 惩罚+2 跳转1",     3,1, 4,1,1,5, 1,3,1, 3,12,0,  0,0,3,1},
    {"三发 小TAGE(256x4)",    3,1, 4,1,1,3, 1,3,1, 3,10,0,  0,0,3,1},
    {"三发 锦标赛",           3,1, 4,1,1,3, 1,3,1, 2,12,10, 0,0,3,1},
    {"三发 非对齐取指",       3,1, 4,0,1,3, 1,3,1, 3,12,0,  0,0,3,1},
    {"三发 2分支",            3,1, 4,1,1,3, 1,3,2, 3,12,0,  0,0,3,1},
    {"三发 2访存",            3,1, 4,1,1,3, 2,3,1, 3,12,0,  0,0,3,1},
    {"三发 store数据不晚取",  3,1, 4,1,1,3, 1,3,1, 3,12,0,  0,0,3,0},
    {"双发 跳转多1拍",        2,1, 4,1,1,3, 1,3,1, 3,12,0,  0,0,2,1},
  };
  printf("%-28s %9s %6s %13s %9s\n", "结构", "周期/迭代", "IPC", "CoreMark/MHz", "误预测率");
  Cfg R{"", 3,1, 4,0,0,3, 1,3,1, 3,12,0, 0,0,3,1}, R2 = R; R2.w = 2; Cfg R4 = R; R4.mem = 2; Cfg Rb = R; Rb.nbr = 2; Cfg Rm = R; Rm.mul_lat = 2; Cfg Rw = R; Rw.w = 4; Cfg Ra = R4; Ra.nbr = 2; Cfg Rp = R; Rp.pen = 4; Cfg Rs = R; Rs.mem = 3; Cfg Rt = Rs; Rt.nbr = 2; Cfg Ru = Rt; Ru.w = 4; Cfg Rv = Rs; Rv.w = 2; Fe F0{256, {8, 24, 60}, 10, 9, 4, 16};
  struct { const char* n; Cfg c; Fe f; } rs[] = {{"基准（现在的 RTL）", R, F0}, {"  每组 2 个分支", Rb, F0}, {"  乘法 2 拍", Rm, F0}, {"  2 访存", R4, F0}, {"  2 访存 + 2 分支", Ra, F0}, {"  四发", Rw, F0}, {"  同基址成对访存", Rs, F0}, {"  同基址成对 + 2 分支", Rt, F0}, {"  同基址成对 + 2 分支，四发", Ru, F0}, {"  同基址成对，双发", Rv, F0}, {"  惩罚 +1", Rp, F0},
    {"RTL方案 4表512 L5/12/27/60", R, {256, {5, 12, 27, 60}, 9, 9, 4, 16}}, {"  3表512 L6/18/48", R, {256, {6, 18, 48}, 9, 9, 4, 16}}, {"  3表1024 L8/24/60", R, {256, {8, 24, 60}, 10, 9, 4, 16}},
    {"  4表256", R, {256, {5, 12, 27, 60}, 8, 9, 4, 16}}, {"  4表1024", R, {256, {5, 12, 27, 60}, 10, 9, 4, 16}}, {"  4表512 L8/16/32/60", R, {256, {8, 16, 32, 60}, 9, 9, 4, 16}}, {"  4表512 L4/10/20/40", R, {256, {4, 10, 20, 40}, 9, 9, 4, 16}},
    {"  NLP 64", R, {64, {5, 12, 27, 60}, 9, 9, 4, 16}}, {"  NLP 1024", R, {1024, {5, 12, 27, 60}, 9, 9, 4, 16}}, {"  双发", R2, {256, {5, 12, 27, 60}, 9, 9, 4, 16}}, {"  2访存口", R4, {256, {5, 12, 27, 60}, 9, 9, 4, 16}} };
  for (auto& r : rs) { uint64_t b, m, y = run(tr, r.c, &b, &m, &r.f); printf("%-34s %9.0f %6.3f %13.3f %8.2f%%\n", r.n, 2.0 * y / it, double(tr.size()) / 2 / y, it * 5e5 / y, 100.0 * m / b); }
  if (ac > 3) for (auto& c : cs) { uint64_t b, m, y = run(tr, c, &b, &m); printf("%-28s %9.0f %6.3f %13.3f %8.2f%%\n", c.name, 2.0 * y / it, double(tr.size()) / 2 / y, it * 5e5 / y, 100.0 * m / b); }
}
