// CPU 核：顺序发射、每拍最多 W 条，RV32IM_Zicsr_Zifencei_Zba_Zbb_Zbs，M 模式
//
//   F0 F1 F2 │ IS │ E1 │ E2 │ E3 │ WB
//             发射  早期ALU 取数  晚期ALU 写寄存器
//             读寄存器 分支  乘法  晚期分支 提交
//             前递   地址        异常、改道
//
// 几条规则：
// 1. E1 到 WB 从不停顿，所有等待都发生在 IS。周期数不定的指令（除法、NICE、外设读）提交以后转成
//    "长指令"，记进 OITF（最多 4 条，编号叫 itag），结果回来时按 itag 写回；用到它的后续指令在 IS 等。
// 2. 每个发射口有两个 ALU。操作数在 IS 没准备好、但两拍以后能准备好的指令照常发射，到 E3 用晚期 ALU 算。
//    所以"取数 + 用这个数"可以同一拍发射。
// 3. store 在 E3 确定不会被取消以后进写缓冲，RAM 端口空闲时写进去；load 在 E2 从写缓冲前递。
module core import rv_pkg::*; #(parameter logic [31:0] RESET_PC = RAM_BASE) (
  input  logic                    clk, rst,
  // 取指口：4 个 32 位 bank，同步读
  output logic [3:0][RAM_AW-5:0]  im_addr,
  input  logic [3:0][31:0]        im_rdata,
  // 数据口：同步读，字节写
  output logic                    dm_en,
  output logic [3:0]              dm_we,
  output logic [RAM_AW-3:0]       dm_addr,
  output logic [31:0]             dm_wdata,
  input  logic [31:0]             dm_rdata,
  // 外设总线：req 保持到 ack
  output logic                    bus_req, bus_we,
  output logic [31:0]             bus_addr, bus_wdata,
  output logic [3:0]              bus_wstrb,
  input  logic                    bus_ack,
  input  logic [31:0]             bus_rdata,
  // NICE 协处理器：请求、响应、访存请求、访存响应四个通道
  output logic                    nice_req_valid,
  input  logic                    nice_req_ready,
  output logic [31:0]             nice_req_inst, nice_req_rs1, nice_req_rs2,
  output logic [ITAGW-1:0]        nice_req_itag,
  input  logic                    nice_rsp_valid,
  output logic                    nice_rsp_ready,
  input  logic [31:0]             nice_rsp_rdat,
  input  logic [ITAGW-1:0]        nice_rsp_itag,
  input  logic                    nice_mem_req_valid,
  output logic                    nice_mem_req_ready,
  input  logic [31:0]             nice_mem_req_addr, nice_mem_req_wdata,
  input  logic                    nice_mem_req_read,
  input  logic [3:0]              nice_mem_req_wmask,
  output logic                    nice_mem_rsp_valid,
  input  logic                    nice_mem_rsp_ready,
  output logic [31:0]             nice_mem_rsp_rdata,
  // 中断、时间
  input  logic                    msip, mtip, meip,
  input  logic [63:0]             mtime,
  // 仿真比对
  output trace_t [W-1:0]          trc,
  output logic                    trc_trap,
  output logic [31:0]             trc_trap_pc,
  output logic [5:0]              trc_trap_cause,
  output logic                    trc_lwb,
  output logic [4:0]              trc_lwb_rd,
  output logic [31:0]             trc_lwb_data
);
  localparam int SELW = $clog2(3*W);
  localparam int NTAG = 1 << ITAGW;
  typedef struct packed {
    uop_t            u;
    logic            late;                    // 在 E3 算
    logic            l1, l2;                  // 操作数在 E2 末尾才拿
    logic [SELW-1:0] s1, s2;                  // 从哪里拿：0.. 同组 E2，W.. 前一组 E3，2W.. 前两组 WB
    logic [31:0]     a, b, c;                 // c = rs2 原值，store 用
    logic [31:0]     r;                       // 早期结果；访存指令是地址；异常是 tval
    logic            taken;
    logic            jmis;                    // jalr 目标猜错
    logic            mmio;
    logic [31:0]     rt;                      // 需要改道时去哪里
  } ex_t;

  logic [W-1:0]        win_v, v_e1, v_e2, v_e3, v_wb;
  uop_t [W-1:0]        win;
  ex_t  [W-1:0]        is_x, e1, e2, e3;
  logic [W-1:0]        issue;
  logic [CW-1:0]       nissue;
  logic [W-1:0][31:0]  r1, sum1, r2x, r3, wb_d;
  logic [W-1:0]        tk1, wb_we;
  logic [W-1:0][4:0]   wb_rd;

  logic                rd1_v, rd3_v;          // E1、E3 改道
  logic [31:0]         rd1_pc, rd3_pc;
  function automatic logic is_long(input uop_t u);  is_long = u.is_div | u.is_nice; endfunction
  function automatic logic is_mem(input uop_t u);   is_mem  = u.is_load | u.is_store; endfunction

  // ============================================================ 取指
  logic [W-1:0]        id_v;
  fb_t  [W-1:0]        id_e;
  uop_t [W-1:0]        id_u;
  logic [CW-1:0]       id_take;
  logic [PKTW-1:0]     fq_ra1, fq_ra2;
  ftq_t                fq1, fq2, fq3;
  logic                redir_fix, nlp_we;
  hist_t               redir_hist;
  logic [RASW-1:0]     redir_ras;
  bpupd_t              upd;
  logic [NLPW+NLPT-1:0] nlp_wkey;
  logic [1:0]          nlp_wslot;
  logic [31:0]         nlp_wtgt;
  ifu #(.RESET_PC(RESET_PC)) u_ifu (
    .clk, .rst, .im_addr, .im_rdata,
    .redir_v(rd3_v | rd1_v), .redir_pc(rd3_v ? rd3_pc : rd1_pc), .redir_fix, .redir_hist, .redir_ras,
    .ftq_ra0(fq_ra1), .ftq_ra1(fq_ra2), .ftq_rd0(fq1), .ftq_rd1(fq2),
    .upd, .nlp_we, .nlp_wkey, .nlp_wslot, .nlp_wtgt, .id_v, .id_e, .id_take);
  for (genvar i = 0; i < W; i++) begin : g_dec
    decoder u_dec (.e(id_e[i]), .u(id_u[i]));
  end

  // 发射窗口：W 条已经译码的指令。每拍把剩下的往前挪，空位由前端补上
  logic [CW:0] nwin, nrem, nid;
  always_comb begin
    nwin = '0; nid = '0;
    for (int i = 0; i < W; i++) begin nwin = nwin + (CW+1)'(win_v[i]); nid = nid + (CW+1)'(id_v[i]); end
    nrem = nwin - (CW+1)'(nissue);
    id_take = (nid < (CW+1)'(W) - nrem) ? CW'(nid) : CW'((CW+1)'(W) - nrem);
  end
  always_ff @(posedge clk) begin
    if (rst || rd1_v || rd3_v) win_v <= '0;
    else for (int j = 0; j < W; j++) win_v[j] <= (CW+1)'(j) < nrem + (CW+1)'(id_take);
    for (int j = 0; j < W; j++) begin
      for (int k = 0; k < W; k++) if ((CW+1)'(j) >= nrem && (CW+1)'(j) - nrem == (CW+1)'(k)) win[j] <= id_u[k];
      for (int k = 0; k < W; k++) if ((CW+1)'(j) < nrem && j + int'(nissue) == k) win[j] <= win[k];
    end
  end

  // ============================================================ IS：发射判断、读寄存器、前递
  logic [2*W-1:0][4:0]  rf_ra;
  logic [2*W-1:0][31:0] rf_rd;
  logic [W-1:0]         rf_we;
  logic [W-1:0][4:0]    rf_wa;
  logic [W-1:0][31:0]   rf_wd;
  regfile u_rf (.clk, .we(rf_we), .wa(rf_wa), .wd(rf_wd), .ra(rf_ra), .rd(rf_rd));

  logic [31:0]          busy;                 // 寄存器在等长指令的结果
  logic [NTAG-1:0]      ot_v, ot_we, ot_nice;
  logic [NTAG-1:0][4:0] ot_rd;
  logic                 drained, sys_fly, lwb_v, nice_out, div_out, sb_room, tag_room;
  logic                 irq;
  logic [5:0]           irq_cause;
  logic [31:0]          mtvec, mepc;
  uop_t [W-1:0]         iu;                   // 换上中断以后的窗口

  always_comb begin
    iu = win;
    if (irq) begin                            // 中断：把下一条指令换成一个"异常"
      iu[0].exc = 1; iu[0].cause = irq_cause; iu[0].imm = '0; iu[0].alu = '0; iu[0].b_imm = 1;
      iu[0].is_alu = 1; iu[0].is_br = 0; iu[0].is_jal = 0; iu[0].is_jalr = 0; iu[0].is_load = 0; iu[0].is_store = 0;
      iu[0].is_mul = 0; iu[0].is_div = 0; iu[0].is_nice = 0; iu[0].is_sys = 0;
      iu[0].rd_we = 0; iu[0].use1 = 0; iu[0].use2 = 0; iu[0].rs1 = '0; iu[0].rs2 = '0;
    end
  end
  always_comb for (int i = 0; i < W; i++) begin rf_ra[2*i] = iu[i].rs1; rf_ra[2*i+1] = iu[i].rs2; end

  logic [W-1:0] gl_ok;                        // 同组里前面的指令，结果在 E2 末尾就有
  always_comb begin
    logic stop, u_mem, u_mul, u_br, u_long, ok, waw;
    logic [1:0] eok, lok;
    logic [1:0][SELW-1:0] src;
    logic [1:0][31:0] val;
    logic [4:0] rs;
    uop_t u;
    stop = 1'b0; u_mem = 1'b0; u_mul = 1'b0; u_br = 1'b0; u_long = 1'b0;
    gl_ok = '0; issue = '0; is_x = '0; nissue = '0;
    eok = '1; lok = '1; src = '0; val = '0; rs = '0; ok = 1'b0; waw = 1'b0;
    for (int i = 0; i < W; i++) begin
      u = iu[i];
      // ---- 找每个操作数最年轻的来源，从老到新覆盖 ----
      for (int s = 0; s < 2; s++) begin
        rs = (s == 0) ? u.rs1 : u.rs2;
        eok[s] = 1'b1; lok[s] = 1'b1; src[s] = '0; val[s] = rf_rd[2*i+s];
        for (int j = 0; j < W; j++) if (v_wb[j] && wb_we[j] && wb_rd[j] == rs) val[s] = wb_d[j];
        for (int j = 0; j < W; j++) if (v_e3[j] && e3[j].u.rd_we && e3[j].u.rd == rs) begin
          val[s] = r3[j]; eok[s] = !is_long(e3[j].u); lok[s] = !is_long(e3[j].u); end
        for (int j = 0; j < W; j++) if (v_e2[j] && e2[j].u.rd_we && e2[j].u.rd == rs) begin
          val[s] = r2x[j]; eok[s] = !(is_long(e2[j].u) || e2[j].u.is_mul || e2[j].late); lok[s] = !is_long(e2[j].u); src[s] = SELW'(2*W + j); end
        for (int j = 0; j < W; j++) if (v_e1[j] && e1[j].u.rd_we && e1[j].u.rd == rs) begin
          val[s] = r1[j]; eok[s] = !(is_long(e1[j].u) || e1[j].u.is_mul || e1[j].u.is_load || e1[j].late); lok[s] = !is_long(e1[j].u); src[s] = SELW'(W + j); end
        for (int j = 0; j < i; j++) if (iu[j].rd_we && iu[j].rd == rs) begin
          eok[s] = 1'b0; lok[s] = gl_ok[j]; src[s] = SELW'(j); end
        if (busy[rs]) begin eok[s] = 1'b0; lok[s] = 1'b0; end
      end
      // ---- 同一个目的寄存器还有长指令没回来，就等 ----
      waw = busy[u.rd];
      for (int j = 0; j < W; j++) begin
        if (v_e1[j] && is_long(e1[j].u) && e1[j].u.rd == u.rd) waw = 1'b1;
        if (v_e2[j] && is_long(e2[j].u) && e2[j].u.rd == u.rd) waw = 1'b1;
        if (v_e3[j] && is_long(e3[j].u) && e3[j].u.rd == u.rd) waw = 1'b1;
        if (j < i && is_long(iu[j]) && iu[j].rd == u.rd) waw = 1'b1;
      end
      waw = waw && u.rd_we;

      ok = win_v[i] && !stop && !sys_fly && !waw;
      if (!(eok[0] || (lok[0] && (u.is_alu || u.is_br || is_long(u))))) ok = 1'b0;
      if (!(eok[1] || (lok[1] && (u.is_alu || u.is_br || is_long(u) || u.is_store)))) ok = 1'b0;
      if (is_mem(u) && (u_mem || u_long || nice_out)) ok = 1'b0;
      if (u.is_store && !sb_room) ok = 1'b0;
      if (u.is_mul && u_mul) ok = 1'b0;
      if ((u.is_br || u.is_jal || u.is_jalr) && u_br) ok = 1'b0;
      if (is_long(u) && (u_long || u_mem || !tag_room)) ok = 1'b0;
      if (u.is_div && div_out) ok = 1'b0;
      if (u.is_sys && !(i == 0 && drained)) ok = 1'b0;
      if (i == W-1 && lwb_v) ok = 1'b0;        // 给长指令的结果留出写口

      issue[i] = ok;
      if (ok) nissue = CW'(i + 1);
      is_x[i].u    = u;
      is_x[i].late = (u.is_alu || u.is_br) && !(eok[0] && eok[1]);
      is_x[i].l1   = !eok[0];
      is_x[i].l2   = !eok[1];
      is_x[i].s1   = src[0];
      is_x[i].s2   = src[1];
      is_x[i].a    = val[0];
      is_x[i].c    = val[1];
      is_x[i].b    = u.b_imm ? u.imm : val[1];
      gl_ok[i]     = (u.is_alu && !is_x[i].late) || u.is_load || u.is_jal || u.is_jalr;
      if (!ok || u.is_sys || u.exc) stop = 1'b1;
      u_mem  = u_mem  | is_mem(u);
      u_mul  = u_mul  | u.is_mul;
      u_br   = u_br   | u.is_br | u.is_jal | u.is_jalr;
      u_long = u_long | is_long(u);
    end
  end

  // ============================================================ E1：早期 ALU、分支、访存地址
  for (genvar i = 0; i < W; i++) begin : g_alu1
    alu u_alu (.op(e1[i].u.alu), .f3(e1[i].u.f3), .a(e1[i].a), .b(e1[i].b), .link(e1[i].u.alt), .y(r1[i]), .sum(sum1[i]), .taken(tk1[i]));
  end
  logic [W-1:0]  mis1, kill1;
  logic [31:0]   br1_pc, br1_alt;
  logic          br1_tk;
  logic          ld1;
  logic [31:0]   ad1;
  logic [31:0]   mul_i, mul_a, mul_b;
  always_comb begin
    rd1_v = 1'b0; rd1_pc = '0; fq_ra1 = '0; br1_pc = '0; br1_tk = 1'b0; ld1 = 1'b0; ad1 = '0; mul_i = '0; mul_a = '0; mul_b = '0;
    for (int i = 0; i < W; i++) begin
      kill1[i] = rd1_v;                        // 前面的分支猜错，后面的取消
      mis1[i]  = v_e1[i] && e1[i].u.is_br && !e1[i].late && tk1[i] != e1[i].u.pred;
      if (v_e1[i] && e1[i].u.is_br) begin rd1_pc = e1[i].u.alt; fq_ra1 = e1[i].u.pkt; br1_pc = e1[i].u.pc; br1_tk = tk1[i]; end
      if (mis1[i]) rd1_v = 1'b1;
      if (v_e1[i] && is_mem(e1[i].u)) begin ad1 = sum1[i]; ld1 = e1[i].u.is_load; end
      if (v_e1[i] && e1[i].u.is_mul) begin mul_i = e1[i].u.insn; mul_a = e1[i].a; mul_b = e1[i].b; end
    end
    br1_alt = rd1_pc;
  end
  logic [31:0] mul_y;
  mul_unit u_mul (.clk, .insn(mul_i), .a(mul_a), .b(mul_b), .y(mul_y));

  // ============================================================ E2：取数、对齐检查、CSR 读、jalr 检查
  // 写缓冲
  typedef struct packed { logic io; logic [31:2] a; logic [31:0] d; logic [3:0] m; } sb_t;
  localparam int SBW = $clog2(SB_N);
  sb_t [SB_N-1:0]  sb;
  logic [SBW-1:0]  sb_h, sb_t_;
  logic [SBW:0]    sb_n;
  logic            sb_push, sb_pop;
  logic            st3_v;                      // E3 里的 store
  sb_t             st3;
  logic [31:0]     ld2, ad2, fw2, ad3;            // ad3：E3 访存指令的地址（load 的 r 在 E3 已经是数据）
  logic [3:0]      fm2;
  logic [2:0]      f32;
  always_comb begin
    ad2 = '0; f32 = '0;
    for (int i = 0; i < W; i++) if (v_e2[i] && is_mem(e2[i].u)) begin ad2 = e2[i].r; f32 = e2[i].u.f3; end
    fm2 = '0; fw2 = '0;
    for (int k = 0; k < SB_N; k++) begin       // 从老到新
      for (int y = 0; y < 4; y++)
        if ((SBW+1)'(k) < sb_n && !sb[SBW'(sb_h + SBW'(k))].io && sb[SBW'(sb_h + SBW'(k))].a[RAM_AW-1:2] == ad2[RAM_AW-1:2] && sb[SBW'(sb_h + SBW'(k))].m[y]) begin
          fm2[y] = 1'b1; fw2[8*y +: 8] = sb[SBW'(sb_h + SBW'(k))].d[8*y +: 8]; end
    end
    for (int y = 0; y < 4; y++)
      if (st3_v && !st3.io && st3.a[RAM_AW-1:2] == ad2[RAM_AW-1:2] && st3.m[y]) begin fm2[y] = 1'b1; fw2[8*y +: 8] = st3.d[8*y +: 8]; end
  end
  function automatic logic [31:0] ld_ext(input logic [31:0] w, input logic [1:0] o, input logic [2:0] f3);
    logic [31:0] t;
    t = w >> {o, 3'b000};
    case (f3[1:0])
      2'd0:    ld_ext = {{24{t[7] & ~f3[2]}}, t[7:0]};
      2'd1:    ld_ext = {{16{t[15] & ~f3[2]}}, t[15:0]};
      default: ld_ext = t;
    endcase
  endfunction
  logic [31:0] ldw2;
  always_comb begin
    for (int y = 0; y < 4; y++) ldw2[8*y +: 8] = fm2[y] ? fw2[8*y +: 8] : dm_rdata[8*y +: 8];
    ld2 = ld_ext(ldw2, ad2[1:0], f32);
    for (int i = 0; i < W; i++) r2x[i] = e2[i].u.is_load ? ld2 : e2[i].r;
  end
  logic [31:0] csr_rd, csr_wd2, csr_wd3;
  always_comb begin
    fq_ra2 = '0;
    for (int i = 0; i < W; i++) if (v_e2[i] && (e2[i].u.is_br || e2[i].u.is_jalr)) fq_ra2 = e2[i].u.pkt;
    case (e2[0].u.f3[1:0])
      2'd1:    csr_wd2 = e2[0].r;
      2'd2:    csr_wd2 = csr_rd | e2[0].r;
      default: csr_wd2 = csr_rd & ~e2[0].r;
    endcase
  end

  // ============================================================ E3：晚期 ALU、乘法结果、异常、改道、提交
  logic [W-1:0][31:0] y3, sum3;
  logic [W-1:0]       tk3, tkx, go3;           // go3 = 这条指令提交
  for (genvar i = 0; i < W; i++) begin : g_alu3
    alu u_alu (.op(e3[i].u.alu), .f3(e3[i].u.f3), .a(e3[i].a), .b(e3[i].b), .link(e3[i].u.alt), .y(y3[i]), .sum(sum3[i]), .taken(tk3[i]));
    assign r3[i]  = e3[i].late ? y3[i] : e3[i].u.is_mul ? mul_y : e3[i].r;
    assign tkx[i] = e3[i].late ? tk3[i] : e3[i].taken;
  end
  logic        trap, mm_ok, mm_go, csr_we, mret3, jmis3;
  logic [5:0]  trap_cause;
  logic [31:0] trap_pc, trap_tval;
  logic        long3;                          // 本拍提交了一条长指令（除法 / NICE）
  logic [$clog2(W)-1:0] ll3, lb3, lm3;         // 长指令、分支、访存指令在哪个口
  always_comb begin
    rd3_v = 1'b0; rd3_pc = '0; trap = 1'b0; trap_cause = '0; trap_pc = '0; trap_tval = '0;
    go3 = '0; mm_go = 1'b0; csr_we = 1'b0; mret3 = 1'b0; jmis3 = 1'b0;
    long3 = 1'b0; ll3 = '0; lb3 = '0; lm3 = '0;
    for (int i = 0; i < W; i++) begin
      if (v_e3[i] && (e3[i].u.is_br || e3[i].u.is_jalr)) lb3 = ($clog2(W))'(i);
      if (v_e3[i] && is_long(e3[i].u)) ll3 = ($clog2(W))'(i);
      if (v_e3[i] && is_mem(e3[i].u))  lm3 = ($clog2(W))'(i);
      if (v_e3[i] && !rd3_v) begin
        go3[i] = 1'b1;
        if (e3[i].u.exc) begin
          rd3_v = 1'b1; rd3_pc = e3[i].rt; go3[i] = 1'b0;
          trap = 1'b1; trap_cause = e3[i].u.cause; trap_pc = e3[i].u.pc; trap_tval = e3[i].r;
        end else if (e3[i].u.is_br && tkx[i] && e3[i].u.imm[1]) begin       // 分支目标没有按 4 字节对齐
          rd3_v = 1'b1; rd3_pc = {mtvec[31:2], 2'b00}; go3[i] = 1'b0;
          trap = 1'b1; trap_cause = 6'd0; trap_pc = e3[i].u.pc; trap_tval = e3[i].u.imm;
        end else if (e3[i].u.is_br && e3[i].late && tk3[i] != e3[i].u.pred) begin
          rd3_v = 1'b1; rd3_pc = e3[i].rt;
        end else if (e3[i].u.is_jalr && e3[i].jmis) begin
          rd3_v = 1'b1; rd3_pc = e3[i].rt; jmis3 = 1'b1;
        end else if (e3[i].u.is_load && e3[i].mmio) begin                   // 外设读：能接就转成长指令，不能接就重来
          rd3_v = 1'b1; rd3_pc = mm_ok ? e3[i].rt : e3[i].u.pc; go3[i] = mm_ok; mm_go = mm_ok;
        end else if (e3[i].u.is_sys) begin
          if (e3[i].u.f3 != 3'd0 && e3[i].u.insn[6:2] == 5'b11100) csr_we = e3[i].u.f3[1:0] == 2'd1 || e3[i].u.insn[19:15] != 0;
          if (e3[i].u.insn == 32'h3020_0073) begin mret3 = 1'b1; rd3_v = 1'b1; rd3_pc = e3[i].rt; end
          if (e3[i].u.insn[6:0] == 7'b0001111 && e3[i].u.f3[0]) begin rd3_v = 1'b1; rd3_pc = e3[i].rt; end   // fence.i
        end
        if (go3[i] && is_long(e3[i].u)) long3 = 1'b1;
      end
    end
  end

  // 改道时恢复预测器的历史和返回地址栈
  logic [31:0] b3_pc;
  logic        b3_br, b3_link, b3_ret, b3_tk;
  assign b3_pc = e3[lb3].u.pc;
  assign b3_br = v_e3[lb3] && (e3[lb3].u.is_br || e3[lb3].u.is_jalr);
  assign b3_link = e3[lb3].u.insn[11:7] == 5'd1 || e3[lb3].u.insn[11:7] == 5'd5;
  assign b3_ret  = !b3_link && (e3[lb3].u.insn[19:15] == 5'd1 || e3[lb3].u.insn[19:15] == 5'd5);
  assign b3_tk   = e3[lb3].u.is_jalr || tkx[lb3];
  always_comb begin
    if (rd3_v) begin
      redir_fix  = b3_br && !trap && !mm_go && !mret3;
      redir_hist = b3_tk ? hist_push(fq3.hist, b3_pc, rd3_pc) : fq3.hist;
      redir_ras  = !e3[lb3].u.is_jalr ? fq3.ras : b3_link ? fq3.ras + 1'b1 : b3_ret ? fq3.ras - 1'b1 : fq3.ras;
    end else begin
      redir_fix  = rd1_v;
      redir_hist = br1_tk ? hist_push(fq1.hist, br1_pc, br1_alt) : fq1.hist;
      redir_ras  = fq1.ras;
    end
  end
  assign nlp_we    = jmis3 && !b3_ret;
  assign nlp_wkey  = fq3.key;
  assign nlp_wslot = 2'(b3_pc[3:2] - fq3.key[1:0]);
  assign nlp_wtgt  = rd3_pc;

  // ============================================================ 流水线寄存器
  always_ff @(posedge clk) begin
    if (rst) begin v_e1 <= '0; v_e2 <= '0; v_e3 <= '0; v_wb <= '0; end
    else begin
      v_e1 <= (rd1_v || rd3_v) ? '0 : issue;
      v_e2 <= rd3_v ? '0 : v_e1 & ~kill1;
      v_e3 <= rd3_v ? '0 : v_e2;
      v_wb <= go3;
    end
    e1  <= is_x;
    fq3 <= fq2;
    ad3 <= ad2;
    csr_wd3 <= csr_wd2;
    for (int i = 0; i < W; i++) begin
      e2[i]       <= e1[i];
      e2[i].r     <= is_mem(e1[i].u) ? sum1[i] : r1[i];
      e2[i].taken <= tk1[i];
      if (e1[i].u.is_jalr) e2[i].u.alt <= {sum1[i][31:1], 1'b0};

      e3[i]       <= e2[i];
      e3[i].r     <= e2[i].u.is_sys ? csr_rd : r2x[i];
      e3[i].mmio  <= e2[i].r[31:RAM_AW] != RAM_BASE[31:RAM_AW];
      e3[i].jmis  <= e2[i].u.alt != fq2.npc;
      e3[i].rt    <= (e2[i].u.is_br || e2[i].u.is_jalr) ? e2[i].u.alt
                   : (e2[i].u.is_sys && e2[i].u.insn[6:0] == 7'b1110011) ? mepc : e2[i].u.pc + 32'd4;
      if (e2[i].u.exc) e3[i].rt <= {mtvec[31:2], 2'b00} + ((mtvec[0] && e2[i].u.cause[5]) ? {25'd0, e2[i].u.cause[4:0], 2'b00} : 32'd0);
      // 地址没对齐
      if (is_mem(e2[i].u) && ((e2[i].u.f3[1:0] == 2'd1 && e2[i].r[0]) || (e2[i].u.f3[1:0] == 2'd2 && e2[i].r[1:0] != 0))) begin
        e3[i].u.exc <= 1'b1; e3[i].u.cause <= e2[i].u.is_load ? 6'd4 : 6'd6;
        e3[i].r <= e2[i].r; e3[i].rt <= {mtvec[31:2], 2'b00};
      end
      if (e2[i].u.is_jalr && e2[i].u.alt[1]) begin
        e3[i].u.exc <= 1'b1; e3[i].u.cause <= 6'd0; e3[i].r <= e2[i].u.alt; e3[i].rt <= {mtvec[31:2], 2'b00};
      end
      // 晚取的操作数
      if (e2[i].l1) e3[i].a <= latemux(e2[i].s1);
      if (e2[i].l2) begin
        if (e2[i].u.is_store) e3[i].c <= latemux(e2[i].s2);
        else                  e3[i].b <= latemux(e2[i].s2);
      end
      wb_we[i] <= e3[i].u.rd_we && !is_long(e3[i].u) && !(e3[i].u.is_load && e3[i].mmio);
      wb_rd[i] <= e3[i].u.rd;
      wb_d[i]  <= r3[i];
    end
  end
  function automatic logic [31:0] latemux(input logic [SELW-1:0] s);
    latemux = '0;
    for (int j = 0; j < W; j++) begin
      if (s == SELW'(j))       latemux = r2x[j];
      if (s == SELW'(W + j))   latemux = r3[j];
      if (s == SELW'(2*W + j)) latemux = wb_d[j];
    end
  endfunction

  // 训练分支预测器
  always_comb begin
    upd.v     = |(go3 & (W'(1) << lb3)) && e3[lb3].u.is_br;
    upd.taken = tkx[lb3];
    upd.mis   = tkx[lb3] != e3[lb3].u.pred;
    upd.pc    = b3_pc;
    upd.hist  = fq3.hist;
    upd.meta  = e3[lb3].u.meta;
  end

  // ============================================================ 写缓冲和数据口
  logic [31:0] c3;
  always_comb begin
    c3     = e3[lm3].c;
    st3_v  = v_e3[lm3] && e3[lm3].u.is_store;
    st3.io = e3[lm3].mmio;
    st3.a  = ad3[31:2];
    case (e3[lm3].u.f3[1:0])
      2'd0:    begin st3.d = {4{c3[7:0]}};  st3.m = 4'b0001 << ad3[1:0]; end
      2'd1:    begin st3.d = {2{c3[15:0]}}; st3.m = 4'b0011 << ad3[1:0]; end
      default: begin st3.d = c3;            st3.m = 4'b1111; end
    endcase
    sb_push = st3_v && go3[lm3];
  end
  logic sb_ram, nm_go, bus_done_st;
  assign sb_ram = sb_n != 0 && !sb[sb_h].io && !ld1;
  assign sb_pop = sb_ram || bus_done_st;
  assign nice_mem_req_ready = !ld1 && !(sb_n != 0 && !sb[sb_h].io) && (!nice_mem_rsp_valid || nice_mem_rsp_ready);
  assign nm_go = nice_mem_req_valid && nice_mem_req_ready;
  always_comb begin
    dm_en = ld1 || sb_ram || nm_go;
    if (ld1)         begin dm_addr = ad1[RAM_AW-1:2]; dm_we = '0; dm_wdata = sb[sb_h].d; end
    else if (sb_ram) begin dm_addr = sb[sb_h].a[RAM_AW-1:2]; dm_we = sb[sb_h].m; dm_wdata = sb[sb_h].d; end
    else             begin dm_addr = nice_mem_req_addr[RAM_AW-1:2]; dm_we = (nm_go && !nice_mem_req_read) ? nice_mem_req_wmask : '0; dm_wdata = nice_mem_req_wdata; end
  end
  assign nice_mem_rsp_rdata = dm_rdata;
  always_ff @(posedge clk) begin
    if (rst) begin sb_h <= '0; sb_t_ <= '0; sb_n <= '0; nice_mem_rsp_valid <= 1'b0; end
    else begin
      if (sb_push) sb_t_ <= sb_t_ + 1'b1;
      if (sb_pop)  sb_h  <= sb_h + 1'b1;
      sb_n <= sb_n + (SBW+1)'(sb_push) - (SBW+1)'(sb_pop);
      if (nm_go) nice_mem_rsp_valid <= 1'b1;
      else if (nice_mem_rsp_ready) nice_mem_rsp_valid <= 1'b0;
    end
    if (sb_push) sb[sb_t_] <= st3;
  end

  // ============================================================ 长指令：OITF、除法、外设、NICE
  logic [ITAGW-1:0] tag_new;
  logic             tag_free;
  logic [2:0]       n_fly_long, n_fly_st, n_ot;
  logic             div_req, div_done, div_ack, mm_busy, mm_done, mm_ack;
  logic [2:0]       div_f3;
  logic [31:0]      div_a, div_b, div_y, mm_data;
  logic [ITAGW-1:0] div_tag, mm_tag, lwb_tag;
  logic [31:0]      lwb_d;
  logic             lwb_wr;
  always_comb begin
    tag_new = '0; tag_free = 1'b0; n_ot = '0;
    for (int k = NTAG-1; k >= 0; k--) begin
      if (!ot_v[k]) begin tag_new = ITAGW'(k); tag_free = 1'b1; end
      n_ot = n_ot + 3'(ot_v[k]);
    end
    n_fly_long = '0; n_fly_st = '0; sys_fly = 1'b0; nice_out = |(ot_v & ot_nice); div_out = 1'b0;
    for (int i = 0; i < W; i++) begin
      n_fly_long = n_fly_long + 3'(v_e1[i] && is_long(e1[i].u)) + 3'(v_e2[i] && is_long(e2[i].u)) + 3'(v_e3[i] && is_long(e3[i].u));
      n_fly_st   = n_fly_st + 3'(v_e1[i] && e1[i].u.is_store) + 3'(v_e2[i] && e2[i].u.is_store) + 3'(v_e3[i] && e3[i].u.is_store);
      if ((v_e1[i] && e1[i].u.is_sys) || (v_e2[i] && e2[i].u.is_sys) || (v_e3[i] && e3[i].u.is_sys)) sys_fly = 1'b1;
      if ((v_e1[i] && e1[i].u.is_nice) || (v_e2[i] && e2[i].u.is_nice) || (v_e3[i] && e3[i].u.is_nice)) nice_out = 1'b1;
      if ((v_e1[i] && e1[i].u.is_div) || (v_e2[i] && e2[i].u.is_div) || (v_e3[i] && e3[i].u.is_div)) div_out = 1'b1;
    end
    if (div_pend) div_out = 1'b1;
    tag_room = n_ot + n_fly_long < 3'(NTAG);
    sb_room  = 4'(sb_n) + 4'(n_fly_st) < 4'(SB_N);
    drained  = !(|v_e1) && !(|v_e2) && !(|v_e3) && !(|v_wb) && sb_n == 0 && n_ot == 0 && !lwb_v;
    mm_ok    = !mm_busy && sb_n == 0 && tag_free;
  end
  logic div_pend;
  assign lwb_wr = lwb_v && !(v_wb[W-1] && wb_we[W-1]);
  always_ff @(posedge clk) begin
    if (rst) begin ot_v <= '0; busy <= '0; div_pend <= 1'b0; div_req <= 1'b0; ot_nice <= '0; ot_we <= '0; end
    else begin
      div_req <= 1'b0;
      if (long3 || mm_go) begin
        ot_v[tag_new]    <= 1'b1;
        ot_nice[tag_new] <= long3 && e3[ll3].u.is_nice;
        ot_we[tag_new]   <= long3 ? e3[ll3].u.rd_we : e3[lm3].u.rd_we;
        ot_rd[tag_new]   <= long3 ? e3[ll3].u.rd : e3[lm3].u.rd;
        if (long3 ? e3[ll3].u.rd_we : e3[lm3].u.rd_we) busy[long3 ? e3[ll3].u.rd : e3[lm3].u.rd] <= 1'b1;
      end
      if (long3 && e3[ll3].u.is_div) begin div_req <= 1'b1; div_pend <= 1'b1; end
      if (div_ack) div_pend <= 1'b0;
      if (lwb_wr) begin
        ot_v[lwb_tag] <= 1'b0;
        if (ot_we[lwb_tag]) busy[ot_rd[lwb_tag]] <= 1'b0;
      end
    end
    if (long3 && e3[ll3].u.is_div) begin div_a <= e3[ll3].a; div_b <= e3[ll3].b; div_f3 <= e3[ll3].u.f3; div_tag <= tag_new; end
  end
  logic div_busy_nc;
  div_unit u_div (.clk, .rst, .start(div_req), .f3(div_f3), .a(div_a), .b(div_b), .busy(div_busy_nc), .done(div_done), .ack(div_ack), .y(div_y));

  // 外设总线：同一时刻只有一个访问。读优先（它提交时写缓冲一定是空的，所以比后来的写更老）
  typedef enum logic [1:0] { B_IDLE, B_RD, B_WR } bst_e;
  bst_e bst;
  logic mm_req;
  logic [31:0] mm_addr;
  logic [2:0]  mm_f3;
  assign bus_done_st = bst == B_WR && bus_ack;
  always_ff @(posedge clk) begin
    if (rst) begin bst <= B_IDLE; bus_req <= 1'b0; mm_req <= 1'b0; mm_done <= 1'b0; end
    else begin
      if (mm_go) mm_req <= 1'b1;
      if (mm_ack) mm_done <= 1'b0;
      case (bst)
        B_IDLE:
          if (mm_req) begin bst <= B_RD; bus_req <= 1'b1; bus_we <= 1'b0; mm_req <= 1'b0; end
          else if (sb_n != 0 && sb[sb_h].io && !mm_go) begin bst <= B_WR; bus_req <= 1'b1; bus_we <= 1'b1; end
        B_RD: if (bus_ack) begin bst <= B_IDLE; bus_req <= 1'b0; mm_done <= 1'b1; end
        default: if (bus_ack) begin bst <= B_IDLE; bus_req <= 1'b0; end
      endcase
    end
    if (mm_go) begin mm_addr <= ad3; mm_f3 <= e3[lm3].u.f3; mm_tag <= tag_new; end
    if (bst == B_RD && bus_ack) mm_data <= ld_ext(bus_rdata, mm_addr[1:0], mm_f3);
    if (bst == B_IDLE) begin
      bus_addr  <= mm_req ? mm_addr : {sb[sb_h].a, 2'b00};
      bus_wdata <= sb[sb_h].d;
      bus_wstrb <= sb[sb_h].m;
    end
  end
  assign mm_busy = mm_req || bst != B_IDLE || mm_done;

  // NICE 请求队列：提交以后才发给协处理器，发之前等写缓冲排空
  typedef struct packed { logic [31:0] i, a, b; logic [ITAGW-1:0] t; } nq_t;
  nq_t [NTAG-1:0]   nq;
  logic [ITAGW-1:0] nq_h, nq_t_;
  logic [ITAGW:0]   nq_n;
  logic             nq_push, nq_pop;
  assign nq_push = long3 && e3[ll3].u.is_nice;
  assign nice_req_valid = nq_n != 0 && sb_n == 0;
  assign nq_pop  = nice_req_valid && nice_req_ready;
  assign nice_req_inst = nq[nq_h].i; assign nice_req_rs1 = nq[nq_h].a; assign nice_req_rs2 = nq[nq_h].b; assign nice_req_itag = nq[nq_h].t;
  always_ff @(posedge clk) begin
    if (rst) begin nq_h <= '0; nq_t_ <= '0; nq_n <= '0; end
    else begin
      if (nq_push) nq_t_ <= nq_t_ + 1'b1;
      if (nq_pop)  nq_h  <= nq_h + 1'b1;
      nq_n <= nq_n + (ITAGW+1)'(nq_push) - (ITAGW+1)'(nq_pop);
    end
    if (nq_push) nq[nq_t_] <= '{i: e3[ll3].u.insn, a: e3[ll3].a, b: e3[ll3].b, t: tag_new};
  end

  // 长指令写回：三个来源选一个，先锁存再写
  logic lwb_can;
  assign lwb_can = !lwb_v || lwb_wr;
  assign mm_ack  = lwb_can && mm_done;
  assign div_ack = lwb_can && div_done && !mm_done;
  assign nice_rsp_ready = lwb_can && !mm_done && !div_done;
  always_ff @(posedge clk) begin
    if (rst) lwb_v <= 1'b0;
    else if (lwb_can) lwb_v <= mm_done || div_done || nice_rsp_valid;
    if (lwb_can) begin
      lwb_d   <= mm_done ? mm_data : div_done ? div_y : nice_rsp_rdat;
      lwb_tag <= mm_done ? mm_tag : div_done ? div_tag : nice_rsp_itag;
    end
  end
  always_comb begin
    for (int i = 0; i < W; i++) begin
      rf_we[i] = v_wb[i] && wb_we[i]; rf_wa[i] = wb_rd[i]; rf_wd[i] = wb_d[i];
    end
    if (lwb_wr) begin rf_we[W-1] = ot_we[lwb_tag]; rf_wa[W-1] = ot_rd[lwb_tag]; rf_wd[W-1] = lwb_d; end
  end

  // ============================================================ CSR
  logic [CW-1:0] ncommit;
  logic [3:0]    ev;
  always_comb begin
    ncommit = '0;
    for (int i = 0; i < W; i++) ncommit = ncommit + CW'(v_wb[i]);
  end
  always_ff @(posedge clk) begin
    ev[0] <= (upd.v && upd.mis) || jmis3;               // 分支、间接跳转猜错
    ev[1] <= win_v[0] && nissue == 0;                   // 有指令但是发不出去
    ev[2] <= !win_v[0];                                 // 前端没有指令
    ev[3] <= upd.v;                                     // 提交的条件分支
  end
  csr_unit u_csr (
    .clk, .rst, .ra(e2[0].u.insn[31:20]), .rd(csr_rd), .we(csr_we), .wa(e3[0].u.insn[31:20]), .wd(csr_wd3),
    .trap, .cause(trap_cause), .epc(trap_pc), .tval(trap_tval), .mret(mret3), .ncommit, .ev, .msip, .mtip, .meip, .mtime,
    .irq, .irq_cause, .mtvec, .mepc);

  // ============================================================ 仿真比对
  always_ff @(posedge clk) begin
    for (int i = 0; i < W; i++) begin
      trc[i].pc    <= e3[i].u.pc;
      trc[i].insn  <= e3[i].u.insn;
      trc[i].pend  <= is_long(e3[i].u) || (e3[i].u.is_load && e3[i].mmio);
      trc[i].st    <= e3[i].u.is_store;
      trc[i].addr  <= ad3;
      trc[i].wdata <= st3.d;
      trc[i].mask  <= st3.m;
      trc[i].we    <= e3[i].u.rd_we;
      trc[i].rd    <= e3[i].u.rd;
      trc[i].data  <= r3[i];
      trc[i].v     <= go3[i] && !rst;
    end
    trc_trap <= trap && !rst; trc_trap_pc <= trap_pc; trc_trap_cause <= trap_cause;
  end
  assign trc_lwb = lwb_wr && ot_we[lwb_tag];
  assign trc_lwb_rd = ot_rd[lwb_tag];
  assign trc_lwb_data = lwb_d;
endmodule
