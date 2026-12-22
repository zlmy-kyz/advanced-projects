// 公共参数、类型和函数
`ifndef ISSUE_W
`define ISSUE_W 3
`endif
package rv_pkg;
  // ---------------- 参数 ----------------
  localparam int W        = `ISSUE_W;        // 每拍最多发射几条：2 或 3
  localparam int CW       = 2;               // 能数到 W 的位宽
  localparam int RAM_AW   = 18;              // 片上 RAM 的字节地址宽度：18 = 256KB
  localparam logic [31:0] RAM_BASE = 32'h8000_0000;

  localparam int FB_N     = 32;              // 取指缓冲的条数（4 个 bank）
  localparam int FBW      = $clog2(FB_N);
  localparam int PKTW     = 6;               // 取指包编号的位宽，FTQ 有 64 项（必须多于在途的包数）
  localparam int RASW     = 3;               // 返回地址栈 8 项
  localparam int NLPW     = 7;               // 下一地址预测器 128 项
  localparam int NLPT     = 9;               // 它的标签位数
  localparam int HISTW    = 64;              // 跳转路径历史
  localparam int TNT      = 3;               // TAGE 带标签的表的张数
  localparam int TIDX     = 10;              // 每张表每个 bank 1024 项
  localparam int TTAG     = 9;               // 标签位数
  localparam int BIDX     = 9;               // 基础表每个 bank 512 项
  localparam int SB_N     = 4;               // 写缓冲
  localparam int ITAGW    = 2;               // 长指令跟踪表 4 项

  typedef logic [HISTW-1:0] hist_t;

  // ---------------- 分支预测用的函数 ----------------
  function automatic int hlen(input int t);  // 每张表看多长的历史
    case (t) 0: hlen = 8; 1: hlen = 24; default: hlen = 60; endcase
  endfunction
  // 把 n 位历史折叠成 w 位
  function automatic logic [15:0] fold(input hist_t h, input int n, input int w);
    logic [15:0] r;
    r = '0;
    for (int i = 0; i < HISTW; i++) if (i < n) r[i % w] = r[i % w] ^ h[i];
    fold = r;
  endfunction
  // blk = 指令地址 [31:4]
  function automatic logic [TIDX-1:0] tage_idx(input int t, input logic [27:0] blk, input hist_t h);
    logic [15:0] f;
    f = fold(h, hlen(t), TIDX);
    tage_idx = blk[TIDX-1:0] ^ TIDX'(blk >> (TIDX - t)) ^ f[TIDX-1:0];
  endfunction
  function automatic logic [TTAG-1:0] tage_tag(input int t, input logic [27:0] blk, input hist_t h);
    logic [15:0] f, g;
    f = fold(h, hlen(t), TTAG);
    g = fold(h, hlen(t), TTAG - 1);
    tage_tag = blk[TTAG-1:0] ^ f[TTAG-1:0] ^ {g[TTAG-2:0], 1'b0};
  endfunction
  // 跳转一次，历史左移 2 位，混入分支地址和目标地址
  function automatic hist_t hist_push(input hist_t h, input logic [31:0] pc, input logic [31:0] tgt);
    hist_push = {h[HISTW-3:0], 2'b00} ^ hist_t'(pc[7:2]) ^ hist_t'(tgt[7:3]);
  endfunction

  typedef struct packed {                    // 预测时读到的内容，训练时要用
    logic [1:0]     prov;                    // 0 = 基础表，1..3 = 第几张带标签的表
    logic [2:0]     ctr;                     // 提供预测的计数器（基础表只用低 2 位）
    logic           alt;                     // 次选的预测
    logic [TNT-1:0] u;                       // 三张表这一项的"有用"位
  } bpmeta_t;

  typedef struct packed {                    // 取指包的信息，按包编号存在 FTQ 里
    hist_t            hist;
    logic [RASW-1:0]  ras;
    logic [31:0]      npc;                   // 预测的下一个取指地址
    logic [NLPW+NLPT-1:0] key;               // 取指包起始地址 [2 +: ...]
  } ftq_t;

  typedef struct packed {                    // 取指缓冲的一项
    logic [31:0]     pc;
    logic [31:0]     insn;
    logic [31:0]     tgt;                    // pc + 立即数（B/J/U 型）
    logic            pred;                   // 预测跳转
    bpmeta_t         meta;
    logic [PKTW-1:0] pkt;
    logic            fault;                  // 取指地址不在 RAM 里
  } fb_t;

  typedef struct packed {                    // 分支提交时训练预测器
    logic            v;
    logic            taken;
    logic            mis;
    logic [31:0]     pc;
    hist_t           hist;
    bpmeta_t         meta;
  } bpupd_t;

  // ---------------- 译码结果 ----------------
  typedef enum logic [2:0] { R_SUM, R_LOGIC, R_SHIFT, R_MISC, R_LINK } rsel_e;
  typedef struct packed {
    rsel_e       rsel;
    logic        sub;                        // 减法、比较
    logic        uns;                        // 无符号比较
    logic [1:0]  sh;                         // sh1add/sh2add/sh3add 的移位量
    logic [1:0]  lop;                        // 0 xor 1 or 2 and
    logic        invb;                       // andn / orn / xnor / bclr
    logic        onehot;                     // bset / bclr / binv：b 换成 1<<b
    logic        right, arith;
    logic [2:0]  misc;                       // 0 slt 1 bext 2 sext.b 3 sext.h 4 zext.h
  } alu_t;

  typedef struct packed {
    logic [31:0] pc, insn, imm, alt;
    logic [4:0]  rd, rs1, rs2;
    logic        rd_we, use1, use2, b_imm;
    logic        is_alu, is_br, is_jal, is_jalr, is_load, is_store, is_mul, is_div, is_nice, is_sys;
    logic        la, lb;                     // rs1 / rs2 可以晚取（到 E3 才用）
    logic        exc;
    logic [5:0]  cause;                      // [5] = 中断
    logic [2:0]  f3;
    alu_t        alu;
    logic        pred;
    bpmeta_t     meta;
    logic [PKTW-1:0] pkt;
  } uop_t;

  // 送给仿真比对用的提交信息
  typedef struct packed {
    logic        v;
    logic [31:0] pc, insn;
    logic        we;
    logic [4:0]  rd;
    logic [31:0] data;
    logic        pend;                       // 结果以后才写回（长指令）
    logic        st;
    logic [31:0] addr, wdata;
    logic [3:0]  mask;
  } trace_t;
endpackage
