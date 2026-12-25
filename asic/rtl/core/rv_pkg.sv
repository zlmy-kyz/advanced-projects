// 公共参数、类型和函数
`ifndef ISSUE_W
`define ISSUE_W 3
`endif
package rv_pkg;
  // ---------------- 参数 ----------------
  localparam int W        = `ISSUE_W;        // 每拍最多发射几条：2 或 3
  localparam int CW       = 2;               // 能数到 W 的位宽
  localparam int RAM_AW   = 16;              // 片上 RAM 的字节地址宽度：16 = 64KB
  localparam logic [31:0] RAM_BASE = 32'h8000_0000;

  localparam int FB_N     = 16;              // 取指缓冲最多存几条还没进窗口的指令（4 个 bank）
  localparam int FBW      = $clog2(FB_N);
  localparam int FPW      = FBW + 1;         // 缓冲里的编号。RAM 有 2 * FB_N 项：进了窗口、还没发射的指令也留在里面
  localparam int PKTW     = 5;               // 取指包编号的位宽，FTQ 有 32 项（必须多于在途的包数）
  localparam int PKB      = 8;               // 取指包不跨 2**PKB 字节的边界
  localparam int RASW     = 2;               // 返回地址栈 4 项
  localparam int NLPW     = 5;               // 下一地址预测器 32 项
  localparam int NLPT     = 9;               // 它的标签位数。加上下标正好是 RAM 里字地址的全部 14 位
  localparam int HISTW    = 64;              // 跳转路径历史
  localparam int TNT      = 3;               // TAGE 带标签的表的张数
  localparam int TIDX     = 8;              // 每张表每个 bank 256 项（SRAM）
  localparam int TTAG     = 9;               // 标签位数
  localparam int BIDX     = 7;               // 基础表每个 bank 128 项
  localparam int SB_N     = 4;               // 写缓冲
  localparam int ITAGW    = 2;               // 长指令跟踪表 4 项

  typedef logic [HISTW-1:0] hist_t;

  // ---------------- 分支预测用的函数 ----------------
  function automatic int hlen(input int t);  // 每张表看多长的历史
    case (t) 0: hlen = 8; 1: hlen = 24; default: hlen = 60; endcase
  endfunction
  // 把 n 位历史折叠成 w 位时，结果的第 b 位要异或哪些历史位（编译期常量）
  function automatic hist_t fold_mask(input int n, input int w, input int b);
    fold_mask = '0;
    for (int i = 0; i < HISTW; i++) if (i < n && i % w == b) fold_mask[i] = 1'b1;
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

  // 预译码：操作码大类，读不读 rs1、rs2，写不写 rd。在 F1 做，F2 的译码和相关性比较就少几级
  typedef struct packed {
    logic u1, u2, we;
    logic lui, auipc, jal, jalr, br, ld, st, opi, op, nice, fen, sys;     // 独热；全 0 = 没有这种操作码
  } pd_t;
  // 只看 i[6:2]（块 RAM 出来已经很晚）：低两位不是 11 的指令一定报异常，归在哪一类、读写哪些寄存器都无所谓
  function automatic pd_t predec(input logic [31:0] i);
    predec = '0;
    predec.lui  = i[6:2] == 5'b01101;  predec.auipc = i[6:2] == 5'b00101;
    predec.jal  = i[6:2] == 5'b11011;  predec.jalr  = i[6:2] == 5'b11001;
    predec.br   = i[6:2] == 5'b11000;
    predec.ld   = i[6:2] == 5'b00000;  predec.st    = i[6:2] == 5'b01000;
    predec.opi  = i[6:2] == 5'b00100;  predec.op    = i[6:2] == 5'b01100;
    predec.nice = i[6:2] == 5'b00010 || i[6:2] == 5'b01010;
    predec.fen  = i[6:2] == 5'b00011;  predec.sys   = i[6:2] == 5'b11100;
    case (i[6:2])
      5'b11001, 5'b00000, 5'b00100: {predec.u1, predec.u2, predec.we} = 3'b101;               // jalr load op-imm
      5'b11000, 5'b01000:           {predec.u1, predec.u2, predec.we} = 3'b110;               // branch store
      5'b01100:                     {predec.u1, predec.u2, predec.we} = 3'b111;               // op
      5'b01101, 5'b00101, 5'b11011: {predec.u1, predec.u2, predec.we} = 3'b001;               // lui auipc jal
      5'b00010, 5'b01010:           {predec.u1, predec.u2, predec.we} = {2'b11, i[14]};     // NICE 的 funct3 = {xd, xs1, xs2}。xs1、xs2 不看（少一级）：不用时照样读，值没人用
      5'b11100:                     {predec.u1, predec.u2, predec.we} = 3'b101;               // CSR。ecall、mret 等的 rd、rs1 本来就是 0。立即数的那几条也当成读 rs1（少看一位），写 CSR 时不用它
      default: ;
    endcase
    if (i[11:7] == 5'd0) predec.we = 1'b0;
  endfunction

  // 发射标志分两级译码，每级正好一个 LUT：这里每一位最多看指令的 6 位，然后 dec_flags 再合成一次。
  // 直接送窗口的指令第一级在 F1 做、第二级在 F2 做，F2 剩下的时间留给相关性比较。
  // 没有的指令不管归在哪一类，都带着异常标记，到 E3 一定被取消，所以只看必要的几位。
  // funct7 里真正有区别的只有 i[30]、i[29]、i[27]、i[25]：
  //   00:0000 01:0001 04:0010 05:0011 10:0100 14:0110 20:1000 24:1010 30:1100 34:1110
  typedef struct packed {
    logic op, opi, br, jr, ld, st, nice;                 // jr：jal、jalr
    logic jal, jalr, mem, brj, bim;                      // brj：分支和跳转；bim：第二个操作数用立即数
    logic am, lm, ls;                                    // lui auipc；再加分支、NICE（能晚算）；再加 store（第二个操作数能晚取）
    logic sy;                                            // 单独走的：CSR 类、fence、目标没有按 4 字节对齐的分支（立即数第 1 位是 1）
    // op 类：归 ALU；归乘法单元；能晚算（不含 sh1add/sh2add/sh3add、slt、sltu，含除法）；不用移位器也能晚算；只能在 0 口（除法、sh?add）；除法；mul 四条；移位
    logic oa, om, ol, oh, o0, od, o2, os;
    // opi 类：归乘法单元（多算了 sext.b、sext.h）；能晚算、不用移位器也能晚算（都少算了 sext.b、sext.h）；是 sext.b、sext.h（addi 也可能是 1，没关系）
    logic im, il, ih, ix;
    logic os0, ns;                                       // op 类里 f3 不是 0、也不是 sh?add；f3 不是 0（opi 类用）
  } pf_t;
  function automatic pf_t preflag(input logic [31:0] i);
    logic [2:0] f3;
    logic       s, q, t;                                 // f3 是 1、5（移位那一类）；24 34；f3 是 2、3（slt、sltu）
    f3 = i[14:12]; s = f3[1:0] == 2'd1; q = i[30] && i[27]; t = f3[2:1] == 2'b01;
    preflag = '0;
    preflag.op   = i[6:2] == 5'b01100;  preflag.opi  = i[6:2] == 5'b00100;
    preflag.br   = i[6:2] == 5'b11000;  preflag.jal  = i[6:2] == 5'b11011;  preflag.jalr = i[6:2] == 5'b11001;
    preflag.ld   = i[6:2] == 5'b00000;  preflag.st   = i[6:2] == 5'b01000;  preflag.nice = i[6:2] == 5'b00010 || i[6:2] == 5'b01010;
    preflag.jr   = i[6:2] == 5'b11011 || i[6:2] == 5'b11001;
    preflag.mem  = i[6:2] == 5'b00000 || i[6:2] == 5'b01000;
    preflag.brj  = i[6:2] == 5'b11000 || i[6:2] == 5'b11011 || i[6:2] == 5'b11001;
    preflag.am   = i[6:2] == 5'b01101 || i[6:2] == 5'b00101;
    preflag.lm   = i[6:2] == 5'b01101 || i[6:2] == 5'b00101 || i[6:2] == 5'b11000 || i[6:2] == 5'b00010 || i[6:2] == 5'b01010;
    preflag.ls   = i[6:2] == 5'b01101 || i[6:2] == 5'b00101 || i[6:2] == 5'b11000 || i[6:2] == 5'b00010 || i[6:2] == 5'b01010 || i[6:2] == 5'b01000;
    preflag.bim  = i[6:2] == 5'b01101 || i[6:2] == 5'b00101 || i[6:2] == 5'b11011 || i[6:2] == 5'b11001 || i[6:2] == 5'b00000 || i[6:2] == 5'b00100
                || i[6:2] == 5'b11100;
    preflag.sy   = i[6:2] == 5'b11100 || i[6:2] == 5'b00011 || (i[6:2] == 5'b11000 && i[8]);
    preflag.oa   = !i[25] && !q && !(i[29] && f3[0]);
    preflag.om   = i[25] ? i[27] || !f3[2] : q || (i[29] && f3[0]);
    preflag.ol   = i[25] ? !i[27] && f3[2] : !i[29] && !q && !t;
    preflag.oh   = i[25] ? !i[27] && f3[2] : !i[29] && !s && !t;
    preflag.o0   = (i[25] && !i[27] && f3[2]) || (i[29] && !f3[0]);
    preflag.od   = i[25] && !i[27] && f3[2];
    preflag.o2   = i[25] && !i[27] && !f3[2];
    preflag.os   = s && !i[25];
    preflag.os0  = f3 != 3'd0 && !(i[29] && !f3[0]);
    preflag.ns   = f3 != 3'd0;
    preflag.im   = s && (i[29] || q);
    preflag.il   = !(s && (i[29] || q)) && !t;
    preflag.ih   = !s && !t;
    preflag.ix   = i[30] && i[29] && !i[27] && f3[2:1] == 2'b00 && i[22];
  endfunction

  typedef struct packed {                    // 取指缓冲的一项
    logic [31:0]     pc;
    logic [31:0]     insn;
    logic [31:0]     tgt;                    // pc + 立即数（B/J/U 型）
    logic            pred;                   // 预测跳转
    bpmeta_t         meta;
    logic [PKTW-1:0] pkt;
    logic            fault;                  // 取指地址不在 RAM 里
    pd_t             pd;                     // F1 预译码的结果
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
    logic        invb;                       // andn / orn / xnor
    logic        right, arith;
    logic [1:0]  misc;                       // 0 slt 1 sext.b 2 sext.h 3 zext.h
  } alu_t;

  typedef struct packed {
    logic [31:0] pc, insn, imm, alt;
    logic [4:0]  rd, rs1, rs2;
    logic        rd_we, b_imm;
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

  // 译码结果分两半存。发射判断和相关性比较要用的（uc_t）放在寄存器里，跟着窗口移位；
  // 其余的（up_t）一直留在取指缓冲的 RAM 里，发射那一拍才按编号读出来
  typedef struct packed {
    logic [4:0]  rd, rs1, rs2;
    logic        rd_we, b_imm;
    logic        is_alu, is_br, is_jal, is_jalr, is_load, is_store, is_mul, is_div, is_nice, is_sys;
    logic        la, lb;
    logic        ls;                         // 不用移位器也能晚算。三发时最后一个口的晚期 ALU 没有移位器
    logic        m2;                         // 是 mul、mulh、mulhsu、mulhu：第二个操作数可以直接拿 load 的数据
    logic        mem, brj, lng;              // load 或 store；分支或跳转；长指令（除法、NICE）
    logic        p0;                         // 只能从 0 口发射：长指令、单独走的、sh1add/sh2add/sh3add
    logic        shr;                        // 移位量来自寄存器（可能多算 rol、bset 这些）
    logic        jr;                         // jal、jalr：结果不等操作数，E1 就有
    logic        nsm;                        // 早期算出来的结果不是加法器直接出来的（逻辑、移位、比较、返回地址……），不能当拍当访存基址
  } uc_t;
  typedef struct packed {
    logic [31:0] pc, insn, imm;
    logic        c8;                         // pc[PKB-1:2] 全是 1（pc + 4 往高位进位）。写缓冲时就算好
    logic        exc;
    logic [5:0]  cause;
    alu_t        alu;
    logic        pred;
    bpmeta_t     meta;
    logic [PKTW-1:0] pkt;
  } up_t;
  // pc + 4，不用长进位链。能执行的指令都在 RAM 里（取指越界的一定报异常，它的 pc + 4 没人用），第 RAM_AW 位以上最多加 1 次
  function automatic logic [31:0] pc_next(input logic [31:0] pc, input logic c8);
    pc_next = {pc[31:RAM_AW+1], pc[RAM_AW] ^ (&pc[RAM_AW-1:PKB] && c8), pc[RAM_AW-1:PKB] + (RAM_AW-PKB)'(c8), pc[PKB-1:2] + (PKB-2)'(1), pc[1:0]};
  endfunction
  // alt：猜跳的分支、以及除分支以外的指令是 pc + 4（猜错以后去哪里、跳转的返回地址、从下一条重新取指），
  // 猜不跳的分支是目标地址（分支的 imm 就是它）
  function automatic uop_t uop_join(input uc_t c, input up_t p);
    uop_join = '{pc: p.pc, insn: p.insn, imm: p.imm, alt: (p.pred || !c.is_br) ? pc_next(p.pc, p.c8) : p.imm, rd: c.rd, rs1: c.rs1, rs2: c.rs2, rd_we: c.rd_we, b_imm: c.b_imm,
                 is_alu: c.is_alu, is_br: c.is_br, is_jal: c.is_jal, is_jalr: c.is_jalr, is_load: c.is_load, is_store: c.is_store,
                 is_mul: c.is_mul, is_div: c.is_div, is_nice: c.is_nice, is_sys: c.is_sys, la: c.la, lb: c.lb, exc: p.exc,
                 cause: p.cause, f3: p.insn[14:12], alu: p.alu, pred: p.pred, meta: p.meta, pkt: p.pkt};
  endfunction

  // E2 里那条 load 的数据，广播给每个用它的地方（ld_or）
  typedef struct packed {
    logic [31:0] d;                          // RAM 来的，按字节对齐好
    logic [3:0]  s4;                         // 符号位的候选：4 个字节的最高位
    logic [3:0]  sn;                         // 选哪个（独热）
    logic [3:0]  ed;                         // 第 y 字节取 d
    logic        eh, eb;                     // [31:16]、[15:8] 填符号位
    logic [31:0] f;                          // 写缓冲来的，按字节对齐好；没有前递的字节是 0
    logic        fse, fsc, fsv, fss;         // 它的符号位 = fse ? fsc : fsv & fss（E3 的 store / 写缓冲）
    logic        w, nb, sx, sb;              // 是字；不是字节；有符号的字节或半字；有符号的字节
  } ldbus_t;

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
