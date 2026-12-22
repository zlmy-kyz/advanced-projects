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
  localparam int NTAG = 1 << ITAGW;
  localparam int SBW  = $clog2(SB_N);
  typedef struct packed {
    uop_t            u;
    logic            late;                    // 在 E3 算
    logic            lng;                     // 长指令（除法 / NICE）
    logic            n1, n2;                  // 在 E1 / E2 时结果还拿不出来
    logic [3*W-1:0]  s1, s2;                  // 晚取的操作数从哪里拿（独热，全 0 = 不用晚取）：同组 E2 / 前一组 E3 / 前两组 WB
    logic [31:0]     a, b, c;                 // c = rs2 原值，store 用
    logic [31:0]     r;                       // 早期结果；访存指令是地址；异常是 tval
    logic            taken;
    // 下面几位在 E2 末尾算好，E3 直接用
    logic            kill;                    // 自己也不提交（异常）
    logic            trig;                    // 一定要改道：异常、jalr 猜错、外设读、mret、fence.i
    logic            jmis, mm;                // jalr 目标猜错；外设读
    logic [31:0]     rt;                      // 改道去哪里
  } ex_t;
  typedef struct packed { logic io; logic [31:2] a; logic [31:0] d; logic [3:0] m; } sb_t;

  logic [W-1:0]        win_v, v_e1, v_e2, v_e3, v_wb;
  uop_t [W-1:0]        win;
  ex_t  [W-1:0]        is_x, e1, e2, e3;
  logic [W-1:0]        issue;                 // 一定是从 0 口开始连续的几个
  logic [W-1:0][31:0]  r1, sum1, r3, wb_d;
  logic [W-1:0]        tk1, wb_we;
  logic [W-1:0][4:0]   wb_rd;
  logic                rd1_v, rd3_v;          // E1、E3 改道
  logic [31:0]         rd1_pc, rd3_pc;
  function automatic logic is_long(input uop_t u);  is_long = u.is_div | u.is_nice; endfunction
  function automatic logic is_mem(input uop_t u);   is_mem  = u.is_load | u.is_store; endfunction

  // ============================================================ 取指
  logic [W-1:0]        id_v;
  logic [W:0]          kiss;                  // 独热：这拍发射了 k 条
  logic [W:0][CW-1:0]  tk_k;                  // 如果发射 k 条，从前端拿走几条
  uop_t [W-1:0]        id_u;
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
    .upd, .nlp_we, .nlp_wkey, .nlp_wslot, .nlp_wtgt, .id_v, .id_u, .kiss, .tk_k);

  // ============================================================ 发射窗口
  // W 条已经译码的指令。先按"窗口里有几条"（寄存器，早）把窗口和前端的指令接成一排，
  // 再按"这拍发射了几条"（晚）整体移位，所以晚到的信号只过一级选择。
  logic                irq, sys_fly, sys_w, sys_q;     // sys_w：CSR 指令在 WB
  logic [5:0]          irq_cause;
  logic [CW-1:0]       nwin;                  // 窗口里有几条
  uop_t [2*W-1:0]      ext, exq;
  logic                conv;                  // 把下一条指令换成中断
  logic [W:0][CW-1:0]  nw_k;
  logic [W:0][W-1:0]   wv_k;
  function automatic uop_t to_irq(input uop_t u, input logic [5:0] cause);
    to_irq = '0;
    to_irq.pc = u.pc; to_irq.insn = u.insn; to_irq.pkt = u.pkt;
    to_irq.exc = 1'b1; to_irq.cause = cause; to_irq.is_alu = 1'b1; to_irq.b_imm = 1'b1;
  endfunction
  // 下一拍的操作数来源，在写窗口的同时就比较好：
  // 对 ext[p] 的每个源寄存器，从年轻到老依次是 ext[p-1..0]、E1、E2、E3 里的指令，找出最年轻的那个（独热）。
  // 发射 k 条以后，ext[q] 里 q < k 的进了 E1，q >= k 的还在窗口（可能同组），其余各级往后走一级。
  typedef struct packed {
    logic [W-1:0] mg, m1, m2, m3, m4;          // 同组、E1、E2、E3、WB
    logic         any;                         // m1..m4 有一个命中（不用读寄存器堆）
    logic         ne;                          // 除 E1 以外的来源里，有 IS 末尾拿不到的（同组、等长指令、上一拍的乘法或晚期 ALU）
    logic         nl;                          // 连 E2 末尾也拿不到（等长指令）
  } src_t;
  src_t [W-1:0][1:0]   sr;                    // 窗口里每条指令两个源操作数
  logic [W-1:0]        wawq;                  // 目的寄存器还有长指令没写回
  logic [2*W-1:0][1:0][2*W-1:0] sx;
  logic [2*W-1:0][1:0][W-1:0]   s1x, s2x, s3x;
  logic [2*W-1:0][1:0]          nlx, nex;
  logic [2*W-1:0]               wawx;
  logic [W-1:0]         w1, w2, w3, w4;       // 各级要写寄存器的口
  logic [NTAG-1:0]      ot_v, ot_we, ot_nice; // 长指令跟踪表
  logic [NTAG-1:0][4:0] ot_rd;
  logic                 long3;
  uop_t                 l3;                   // E3 的长指令
  function automatic logic wait_long(input logic [4:0] x);
    wait_long = long3 && l3.rd_we && l3.rd == x;
    for (int t = 0; t < NTAG; t++) if (ot_v[t] && ot_we[t] && ot_rd[t] == x) wait_long = 1'b1;
  endfunction
  always_comb begin
    logic [4:0]     rs;
    logic [2*W-1:0] mx;
    logic [W-1:0]   ma, mb, mc;
    rs = '0; mx = '0; ma = '0; mb = '0; mc = '0;
    for (int p = 0; p < 2*W; p++) begin
      for (int s = 0; s < 2; s++) begin
        rs = (s == 0) ? ext[p].rs1 : ext[p].rs2;
        mx = '0; ma = '0; mb = '0; mc = '0;
        for (int q = 0; q < p; q++) mx[q] = ext[q].rd_we && ext[q].rd == rs;
        for (int i = 0; i < W; i++) begin
          ma[i] = w1[i] && e1[i].u.rd == rs; mb[i] = w2[i] && e2[i].u.rd == rs; mc[i] = w3[i] && e3[i].u.rd == rs; end
        // 同一级里选最年轻的（编号最大的），再按级从年轻到老排除
        for (int q = 0; q < 2*W; q++) sx[p][s][q] = mx[q] && !(|(mx >> (q + 1)));
        for (int i = 0; i < W; i++) begin
          s1x[p][s][i] = ma[i] && !(|(ma >> (i + 1))) && !(|mx);
          s2x[p][s][i] = mb[i] && !(|(mb >> (i + 1))) && !(|mx) && !(|ma);
          s3x[p][s][i] = mc[i] && !(|(mc >> (i + 1))) && !(|mx) && !(|ma) && !(|mb);
        end
        nlx[p][s] = wait_long(rs);
        for (int i = 0; i < W; i++) if ((s1x[p][s][i] && e1[i].lng) || (s2x[p][s][i] && e2[i].lng)) nlx[p][s] = 1'b1;
        nex[p][s] = nlx[p][s];
        for (int i = 0; i < W; i++) if (s1x[p][s][i] && e1[i].n2) nex[p][s] = 1'b1;
      end
      wawx[p] = wait_long(ext[p].rd);
      for (int q = 0; q < p; q++) if (is_long(ext[q]) && ext[q].rd == ext[p].rd) wawx[p] = 1'b1;
      for (int i = 0; i < W; i++) if ((w1[i] && e1[i].lng && e1[i].u.rd == ext[p].rd) || (w2[i] && e2[i].lng && e2[i].u.rd == ext[p].rd)) wawx[p] = 1'b1;
      wawx[p] = wawx[p] && ext[p].rd_we;
    end
  end
  always_ff @(posedge clk)
    for (int j = 0; j < W; j++) for (int k = 0; k <= W; k++) if (kiss[k] && j + k < 2*W) begin
      wawq[j] <= wawx[j + k] && !(j == 0 && conv);
      for (int s = 0; s < 2; s++) begin
        sr[j][s] <= '0;
        if (!(j == 0 && conv)) begin
          for (int i = 0; i < W; i++) begin
            sr[j][s].mg[i] <= i < j && sx[j + k][s][i + k];
            sr[j][s].m1[i] <= i < k && sx[j + k][s][i];
          end
          sr[j][s].m2 <= s1x[j + k][s]; sr[j][s].m3 <= s2x[j + k][s]; sr[j][s].m4 <= s3x[j + k][s];
          sr[j][s].any <= |(sx[j + k][s] & ((2*W)'(1) << k) - 1'b1) || |s1x[j + k][s] || |s2x[j + k][s] || |s3x[j + k][s];
          sr[j][s].nl <= nlx[j + k][s];
          sr[j][s].ne <= nex[j + k][s] || |(sx[j + k][s] >> k);
        end
      end
    end
  assign conv = irq && !sys_fly && !sys_q && !(win_v[0] && win[0].is_sys);
  always_comb begin
    for (int p = 0; p < 2*W; p++) begin
      ext[p] = id_u[W-1];
      for (int n = 0; n <= W; n++) if (nwin == CW'(n)) begin
        if (p < n) ext[p] = win[p < W ? p : W-1];
        else if (p - n < W) ext[p] = id_u[p - n];
      end
      exq[p] = conv ? to_irq(ext[p], irq_cause) : ext[p];
    end
    for (int k = 0; k <= W; k++) begin                      // 假设发射 k 条
      tk_k[k] = '0; nw_k[k] = '0; wv_k[k] = '0;
      for (int n = 0; n <= W; n++) if (nwin == CW'(n) && k <= n) begin
        for (int t = 1; t <= W; t++) if (id_v[t-1] && t <= W - n + k) tk_k[k] = CW'(t);          // id_v 总是从 0 开始连续
        for (int j = 0; j < W; j++) wv_k[k][j] = j < n - k || (j - (n - k) < W && id_v[j - (n - k) < 0 ? 0 : j - (n - k)]);
      end
      for (int j = 0; j < W; j++) if (wv_k[k][j]) nw_k[k] = CW'(j + 1);
    end
    kiss[0] = !issue[0];
    for (int k = 1; k < W; k++) kiss[k] = issue[k-1] && !issue[k];
    kiss[W] = issue[W-1];
  end
  always_ff @(posedge clk) begin
    if (rst || rd1_v || rd3_v) begin win_v <= '0; nwin <= '0; end
    else for (int k = 0; k <= W; k++) if (kiss[k]) begin win_v <= wv_k[k]; nwin <= nw_k[k]; end
    for (int j = 0; j < W; j++) for (int k = 0; k <= W; k++)
      if (kiss[k] && j + k < 2*W) win[j] <= (j == 0) ? exq[j + k] : ext[j + k];
  end

  // ============================================================ IS：发射判断、读寄存器、前递
  logic [2*W-1:0][4:0]  rf_ra;
  logic [2*W-1:0][31:0] rf_rd;
  logic [W-1:0]         rf_we;
  logic [W-1:0][4:0]    rf_wa;
  logic [W-1:0][31:0]   rf_wd;
  regfile u_rf (.clk, .we(rf_we), .wa(rf_wa), .wd(rf_wd), .ra(rf_ra), .rd(rf_rd));

  logic                 drained, lwb_v, nice_out, div_out, sb_room, tag_room;
  logic [31:0]          mtvec, mepc, ld2;
  logic [W-1:0]         gl_ok;                // 同组里前面的指令，结果在 E2 末尾就有
  always_comb for (int i = 0; i < W; i++) begin
    rf_ra[2*i] = win[i].rs1; rf_ra[2*i+1] = win[i].rs2;
    w1[i] = v_e1[i] && e1[i].u.rd_we; w2[i] = v_e2[i] && e2[i].u.rd_we; w3[i] = v_e3[i] && e3[i].u.rd_we; w4[i] = v_wb[i] && wb_we[i];
  end
  always_comb begin
    logic stop, u_mem, u_mul, u_br, u_long, ok, sld;
    logic [1:0] eok, lok;
    logic [1:0][31:0] val;
    src_t m;
    uop_t u;
    stop = 1'b0; u_mem = 1'b0; u_mul = 1'b0; u_br = 1'b0; u_long = 1'b0;
    gl_ok = '0; issue = '0; is_x = '0;
    eok = '1; lok = '1; val = '0; ok = 1'b0; sld = 1'b0; m = '0;
    for (int i = 0; i < W; i++) begin
      u = win[i];
      for (int s = 0; s < 2; s++) begin
        m = sr[i][s];
        // eok：IS 末尾就能拿到；lok：最晚到 E2 末尾能拿到
        eok[s] = !m.ne; lok[s] = !m.nl;
        val[s] = m.any ? '0 : rf_rd[2*i+s];
        sld = 1'b0;
        for (int j = 0; j < W; j++) begin
          if (m.m1[j] && e1[j].n1) eok[s] = 1'b0;
          if ((m.m1[j] && e1[j].lng) || (m.mg[j] && !gl_ok[j])) lok[s] = 1'b0;
          val[s] = val[s] | ({32{m.m2[j] & ~e2[j].u.is_load}} & e2[j].r) | ({32{m.m4[j]}} & wb_d[j]);
          sld = sld | (m.m2[j] & e2[j].u.is_load);
        end
        for (int j = 0; j < W; j++) val[s] = val[s] | ({32{m.m3[j]}} & r3[j]);
        for (int j = 0; j < W; j++) val[s] = val[s] | ({32{m.m1[j]}} & r1[j]);
        val[s] = val[s] | ({32{sld}} & ld2);
      end

      ok = win_v[i] && !stop && !sys_fly && !wawq[i];
      if (!(eok[0] || (lok[0] && u.la)) || !(eok[1] || (lok[1] && u.lb))) ok = 1'b0;
      if (is_mem(u) && (u_mem || u_long || nice_out)) ok = 1'b0;
      if (u.is_store && !sb_room) ok = 1'b0;
      if (u.is_mul && u_mul) ok = 1'b0;
      if ((u.is_br || u.is_jal || u.is_jalr) && u_br) ok = 1'b0;
      if (is_long(u) && (u_long || u_mem || u_br || !tag_room)) ok = 1'b0;   // 不和前面的分支同组：到 E3 时一定会提交
      if (u.is_div && div_out) ok = 1'b0;
      if (u.is_sys && !(i == 0 && drained)) ok = 1'b0;
      if (i == W-1 && lwb_v) ok = 1'b0;        // 给长指令的结果留出写口

      issue[i] = ok;
      is_x[i].u    = u;
      is_x[i].late = (u.is_alu || u.is_br) && !(eok[0] && eok[1]);
      is_x[i].lng  = is_long(u);
      is_x[i].n1   = is_long(u) || u.is_mul || u.is_load || is_x[i].late;
      is_x[i].n2   = is_long(u) || u.is_mul || is_x[i].late;
      is_x[i].s1   = eok[0] ? '0 : {sr[i][0].m2, sr[i][0].m1, sr[i][0].mg};
      is_x[i].s2   = eok[1] ? '0 : {sr[i][1].m2, sr[i][1].m1, sr[i][1].mg};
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
  logic [W-1:0]  kill1;
  logic [31:0]   br1_pc;
  logic          br1_tk;
  logic          ld1, st1, st2;                // E1 / E2 里有 load / store（同组最多一条访存）
  logic [31:0]   ad1, ad2, ad3, ma1, mb1;
  logic [2:0]    f31, f32, f33;
  logic [31:0]   mul_i, mul_a, mul_b;
  always_comb begin
    rd1_v = 1'b0; rd1_pc = '0; fq_ra1 = '0; br1_pc = '0; br1_tk = 1'b0; ld1 = 1'b0; st1 = 1'b0; ma1 = '0; mb1 = '0; f31 = '0; mul_i = '0; mul_a = '0; mul_b = '0;
    for (int i = 0; i < W; i++) begin
      kill1[i] = rd1_v;                        // 前面的分支猜错，后面的取消
      if (v_e1[i] && e1[i].u.is_br) begin
        rd1_pc = rd1_pc | e1[i].u.alt; fq_ra1 = fq_ra1 | e1[i].u.pkt; br1_pc = br1_pc | e1[i].u.pc; br1_tk = br1_tk | !e1[i].u.pred;
        if (!e1[i].late && tk1[i] != e1[i].u.pred) rd1_v = 1'b1;
      end
      if (v_e1[i] && is_mem(e1[i].u)) begin ma1 = ma1 | e1[i].a; mb1 = mb1 | e1[i].b; f31 = f31 | e1[i].u.f3; end
      ld1 = ld1 | (v_e1[i] && e1[i].u.is_load);
      st1 = st1 | (v_e1[i] && e1[i].u.is_store);
      if (v_e1[i] && e1[i].u.is_mul) begin mul_i = mul_i | e1[i].u.insn; mul_a = mul_a | e1[i].a; mul_b = mul_b | e1[i].b; end
    end
  end
  assign ad1 = ma1 + mb1;
  logic [31:0] mul_y;
  mul_unit u_mul (.clk, .insn(mul_i), .a(mul_a), .b(mul_b), .y(mul_y));

  // 写缓冲前递：在 E1 就比较好"基址 + 偏移 是否等于某个 store 的地址"（不用等加法器进位），E2 只剩选数据
  sb_t [SB_N-1:0]  sb;
  logic [SBW-1:0]  sb_h, sb_t_;
  logic [SBW:0]    sb_n;
  logic            sb_push, sb_pop, st3_v, io2;
  sb_t             st3;                        // E3 里的 store
  logic [3:0]      stm2;                       // E2 里的 store 写哪些字节
  logic [3:0][SB_N:0] fs1, fs2;                // 每个字节从哪里前递（独热）：写缓冲的某一项，或者 E3 的 store
  function automatic logic same_word(input logic [RAM_AW-1:0] a, input logic [RAM_AW-1:0] b, input logic [RAM_AW-1:2] k);
    logic [RAM_AW:2] c;
    logic [2:0] lo;
    lo = {1'b0, a[1:0]} + {1'b0, b[1:0]};
    c[2] = lo[2];
    same_word = 1'b1;
    for (int i = 2; i < RAM_AW; i++) begin
      c[i+1] = (a[i] & b[i]) | ((a[i] | b[i]) & ~k[i]);
      if ((a[i] ^ b[i] ^ k[i]) != c[i]) same_word = 1'b0;
    end
  endfunction
  function automatic logic [3:0] st_mask(input logic [2:0] f3, input logic [1:0] o);
    st_mask = f3[1] ? 4'b1111 : f3[0] ? 4'b0011 << o : 4'b0001 << o;
  endfunction
  assign io2  = ad2[31:RAM_AW] != RAM_BASE[31:RAM_AW];
  assign stm2 = st_mask(f32, ad2[1:0]);
  logic [SB_N-1:0] sb_v;                       // 每一项有效并且是写 RAM 的
  function automatic logic younger(input int l, input int k, input logic [SBW-1:0] h);   // 队头是 h 时，l 项比 k 项年轻
    younger = SBW'(SBW'(l) - h) > SBW'(SBW'(k) - h);
  endfunction
  always_comb begin
    logic [SB_N-1:0] hit, c;
    logic h2, h3;
    for (int k = 0; k < SB_N; k++) hit[k] = sb_v[k] && same_word(ma1[RAM_AW-1:0], mb1[RAM_AW-1:0], sb[k].a[RAM_AW-1:2]);
    h3 = st3_v && !st3.io && same_word(ma1[RAM_AW-1:0], mb1[RAM_AW-1:0], ad3[RAM_AW-1:2]);
    h2 = st2 && !io2 && same_word(ma1[RAM_AW-1:0], mb1[RAM_AW-1:0], ad2[RAM_AW-1:2]);
    for (int y = 0; y < 4; y++) begin
      for (int k = 0; k < SB_N; k++) c[k] = hit[k] && sb[k].m[y];
      for (int k = 0; k < SB_N; k++) begin     // 有更年轻的也命中，就不选这一项
        fs1[y][k] = c[k];
        for (int l = 0; l < SB_N; l++) if (l != k && c[l] && younger(l, k, sb_h)) fs1[y][k] = 1'b0;
        if (h3 && st3.m[y]) fs1[y][k] = sb_t_ == SBW'(k);     // 下一拍它在写缓冲里
        if (h2 && stm2[y])  fs1[y][k] = 1'b0;
      end
      fs1[y][SB_N] = h2 && stm2[y];            // 下一拍它在 E3
    end
  end

  // ============================================================ E2：取数、对齐检查、CSR 读、jalr 检查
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
    for (int y = 0; y < 4; y++) begin
      ldw2[8*y +: 8] = (|fs2[y]) ? 8'd0 : dm_rdata[8*y +: 8];
      for (int k = 0; k < SB_N; k++) ldw2[8*y +: 8] = ldw2[8*y +: 8] | ({8{fs2[y][k]}} & sb[k].d[8*y +: 8]);
      ldw2[8*y +: 8] = ldw2[8*y +: 8] | ({8{fs2[y][SB_N]}} & st3.d[8*y +: 8]);
    end
    ld2 = ld_ext(ldw2, ad2[1:0], f32);
  end
  logic [31:0] csr_rd, csr_wd2;
  logic        bad2;                           // 访存地址没对齐
  assign bad2 = (f32[1:0] == 2'd1 && ad2[0]) || (f32[1:0] == 2'd2 && ad2[1:0] != 0);
  always_comb begin
    fq_ra2 = '0;
    for (int i = 0; i < W; i++) if (v_e2[i] && (e2[i].u.is_br || e2[i].u.is_jalr)) fq_ra2 = fq_ra2 | e2[i].u.pkt;
    case (e2[0].u.f3[1:0])
      2'd1:    csr_wd2 = e2[0].r;
      2'd2:    csr_wd2 = csr_rd | e2[0].r;
      default: csr_wd2 = csr_rd & ~e2[0].r;
    endcase
  end
  ex_t [W-1:0] n3;                             // 进 E3 的内容
  always_comb for (int i = 0; i < W; i++) begin
    logic sysop, ex;
    n3[i] = e2[i];
    sysop = e2[i].u.is_sys && e2[i].u.insn[6:0] == 7'b1110011;
    ex    = e2[i].u.exc;
    n3[i].r = sysop ? csr_rd : e2[i].u.is_load ? ld2 : e2[i].r;
    if (ex) n3[i].r = e2[i].u.cause == 6'd2 ? e2[i].u.insn : (e2[i].u.cause == 6'd1 || e2[i].u.cause == 6'd3) ? e2[i].u.pc
                    : e2[i].u.cause == 6'd0 ? e2[i].u.imm : 32'd0;
    else if (is_mem(e2[i].u) && bad2)             begin ex = 1'b1; n3[i].u.cause = e2[i].u.is_load ? 6'd4 : 6'd6; n3[i].r = e2[i].r; end
    else if (e2[i].u.is_jalr && e2[i].u.alt[1])   begin ex = 1'b1; n3[i].u.cause = 6'd0; n3[i].r = e2[i].u.alt; end
    else if (e2[i].u.is_br && e2[i].u.is_sys && e2[i].taken) begin ex = 1'b1; n3[i].u.cause = 6'd0; n3[i].r = e2[i].u.imm; end   // 分支目标没对齐（单独发射）
    n3[i].kill = ex;
    n3[i].u.exc = ex;
    n3[i].jmis = e2[i].u.is_jalr && e2[i].u.alt != fq2.npc;
    n3[i].mm   = e2[i].u.is_load && io2;
    n3[i].trig = ex || n3[i].jmis || n3[i].mm || (sysop && e2[i].u.insn == 32'h3020_0073) || (e2[i].u.insn[6:0] == 7'b0001111 && e2[i].u.f3[0]);
    if (ex)                                       n3[i].rt = {mtvec[31:2], 2'b00} + ((mtvec[0] && e2[i].u.cause[5]) ? {25'd0, e2[i].u.cause[4:0], 2'b00} : 32'd0);
    else if (e2[i].u.is_br || e2[i].u.is_jalr)    n3[i].rt = e2[i].u.alt;
    else if (sysop)                               n3[i].rt = mepc;
    else                                          n3[i].rt = e2[i].u.pc + 32'd4;
    // 晚取的操作数
    if (|e2[i].s1) n3[i].a = latemux(e2[i].s1);
    if (|e2[i].s2) begin
      if (e2[i].u.is_store) n3[i].c = latemux(e2[i].s2);
      else                  n3[i].b = latemux(e2[i].s2);
    end
  end
  function automatic logic [31:0] latemux(input logic [3*W-1:0] s);
    logic l;
    latemux = '0; l = 1'b0;
    for (int j = 0; j < W; j++) begin
      latemux = latemux | ({32{s[j] & ~e2[j].u.is_load}} & e2[j].r) | ({32{s[2*W+j]}} & wb_d[j]);
      l = l | (s[j] & e2[j].u.is_load);
    end
    for (int j = 0; j < W; j++) latemux = latemux | ({32{s[W+j]}} & r3[j]);
    latemux = latemux | ({32{l}} & ld2);
  endfunction

  // ============================================================ E3：晚期 ALU、乘法结果、改道、提交
  logic [W-1:0][31:0] y3, sum3;
  logic [W-1:0]       tk3, tkx, go3, trig3;    // go3 = 这条指令提交
  for (genvar i = 0; i < W; i++) begin : g_alu3
    alu u_alu (.op(e3[i].u.alu), .f3(e3[i].u.f3), .a(e3[i].a), .b(e3[i].b), .link(e3[i].u.alt), .y(y3[i]), .sum(sum3[i]), .taken(tk3[i]));
    assign r3[i]    = e3[i].late ? y3[i] : e3[i].u.is_mul ? mul_y : e3[i].r;
    assign tkx[i]   = e3[i].late ? tk3[i] : e3[i].taken;
    assign trig3[i] = v_e3[i] && (e3[i].trig || (e3[i].u.is_br && e3[i].late && tk3[i] != e3[i].u.pred));
  end
  logic         mm_ok, mm_go;
  logic [W-1:0] ob3, om3, ol3;                 // 独热：分支、访存、长指令在哪个口
  always_comb begin
    logic older;
    older = 1'b0; rd3_pc = '0; mm_go = 1'b0; long3 = 1'b0;
    for (int i = 0; i < W; i++) begin
      ob3[i] = v_e3[i] && (e3[i].u.is_br || e3[i].u.is_jalr);
      om3[i] = v_e3[i] && is_mem(e3[i].u);
      ol3[i] = v_e3[i] && e3[i].lng;
      long3  = long3 | ol3[i];
      go3[i] = v_e3[i] && !older && !e3[i].kill && !(e3[i].mm && !mm_ok);
      if (trig3[i] && !older) rd3_pc = rd3_pc | ((e3[i].mm && !mm_ok && !e3[i].kill) ? e3[i].u.pc : e3[i].rt);   // 外设读：能接就转成长指令，不能接就重来
      if (v_e3[i] && e3[i].mm && !e3[i].kill && !older) mm_go = mm_ok;
      older = older | trig3[i];
    end
    rd3_v = older;
  end

  // 改道时恢复预测器的历史和返回地址栈
  uop_t        b3;
  logic        b3_v, b3_link, b3_ret, b3_tk, b3_jm;
  logic [31:0] b3_rt;
  always_comb begin
    b3 = '0; b3_v = |ob3; b3_tk = 1'b0; b3_rt = '0; b3_jm = 1'b0;
    for (int i = 0; i < W; i++) if (ob3[i]) begin b3 = b3 | e3[i].u; b3_tk = b3_tk | tkx[i] | e3[i].u.is_jalr; b3_rt = b3_rt | e3[i].rt; b3_jm = b3_jm | (e3[i].jmis && go3[i]); end
    b3_link = b3.insn[11:7] == 5'd1 || b3.insn[11:7] == 5'd5;
    b3_ret  = !b3_link && (b3.insn[19:15] == 5'd1 || b3.insn[19:15] == 5'd5);
    if (rd3_v) begin
      redir_fix  = b3_v;
      redir_hist = (!b3.pred || b3.is_jalr) ? hist_push(fq3.hist, b3.pc, b3_rt) : fq3.hist;
      redir_ras  = !b3.is_jalr ? fq3.ras : b3_link ? fq3.ras + 1'b1 : b3_ret ? fq3.ras - 1'b1 : fq3.ras;
    end else begin
      redir_fix  = rd1_v;
      redir_hist = br1_tk ? hist_push(fq1.hist, br1_pc, rd1_pc) : fq1.hist;
      redir_ras  = fq1.ras;
    end
  end
  assign nlp_we    = b3_jm && !b3_ret;
  assign nlp_wkey  = fq3.key;
  assign nlp_wslot = 2'(b3.pc[3:2] - fq3.key[1:0]);
  assign nlp_wtgt  = b3_rt;

  // ============================================================ 流水线寄存器
  always_ff @(posedge clk) begin
    if (rst) begin v_e1 <= '0; v_e2 <= '0; v_e3 <= '0; v_wb <= '0; st2 <= 1'b0; end
    else begin
      v_e1 <= (rd1_v || rd3_v) ? '0 : issue;
      v_e2 <= rd3_v ? '0 : v_e1 & ~kill1;
      v_e3 <= rd3_v ? '0 : v_e2;
      v_wb <= go3;
      st2  <= st1 && !rd3_v;                   // 可能比 v_e2 多算（同组前面的分支猜错），那时后面的 load 也会被取消
    end
    e1  <= is_x;
    e3  <= n3;
    fq3 <= fq2;
    ad2 <= ad1; ad3 <= ad2; f32 <= f31; f33 <= f32; fs2 <= fs1;
    for (int i = 0; i < W; i++) begin
      e2[i]       <= e1[i];
      e2[i].r     <= is_mem(e1[i].u) ? sum1[i] : r1[i];
      e2[i].taken <= tk1[i];
      if (e1[i].u.is_jalr) e2[i].u.alt <= {sum1[i][31:1], 1'b0};
      wb_we[i] <= e3[i].u.rd_we && !e3[i].lng && !e3[i].mm;
      wb_rd[i] <= e3[i].u.rd;
      wb_d[i]  <= r3[i];
    end
  end

  // 训练分支预测器
  always_comb begin
    upd.v     = |(go3 & ob3) && b3.is_br;
    upd.taken = b3_tk;
    upd.mis   = b3_tk != b3.pred;
    upd.pc    = b3.pc;
    upd.hist  = fq3.hist;
    upd.meta  = b3.meta;
  end

  // ============================================================ 写缓冲和数据口
  logic [31:0] c3;
  logic        io3;
  always_comb begin
    c3 = '0; st3_v = 1'b0;
    for (int i = 0; i < W; i++) if (om3[i]) begin c3 = c3 | e3[i].c; st3_v = st3_v | e3[i].u.is_store; end
    st3.io = io3;
    st3.a  = ad3[31:2];
    st3.m  = st_mask(f33, ad3[1:0]);
    st3.d  = f33[1] ? c3 : f33[0] ? {2{c3[15:0]}} : {4{c3[7:0]}};
    sb_push = st3_v && |(go3 & om3);
  end
  always_ff @(posedge clk) io3 <= io2;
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
    if (rst) begin sb_h <= '0; sb_t_ <= '0; sb_n <= '0; sb_v <= '0; nice_mem_rsp_valid <= 1'b0; end
    else begin
      if (sb_push) sb_t_ <= sb_t_ + 1'b1;
      if (sb_pop)  begin sb_h <= sb_h + 1'b1; sb_v[sb_h] <= 1'b0; end
      if (sb_push) sb_v[sb_t_] <= !st3.io;
      sb_n <= sb_n + (SBW+1)'(sb_push) - (SBW+1)'(sb_pop);
      if (nm_go) nice_mem_rsp_valid <= 1'b1;
      else if (nice_mem_rsp_ready) nice_mem_rsp_valid <= 1'b0;
    end
    if (st3_v) sb[sb_t_] <= st3;               // 被取消的也写，反正 sb_t_ 不动，下次覆盖
  end

  // ============================================================ 长指令：OITF、除法、外设、NICE
  logic [ITAGW-1:0] tag_new;
  logic             tag_free;
  logic [2:0]       stq, lgq;
  logic [ITAGW:0]   n_ot;
  logic             div_req, div_done, div_ack, mm_busy, mm_done, mm_ack, div_pend;
  logic [2:0]       div_f3;
  logic [31:0]      div_a, div_b, div_y, mm_data;
  logic [ITAGW-1:0] div_tag, mm_tag, lwb_tag;
  logic [31:0]      lwb_d;
  logic             lwb_wr;
  logic [31:0]      l3_a, l3_b;
  logic             mq_v, mq_we;               // 刚提交的外设读（打一拍再登记，后面的指令这时都已经取消了）
  logic [4:0]       mq_rd;
  always_comb begin
    tag_new = '0; tag_free = 1'b0;
    for (int k = NTAG-1; k >= 0; k--) if (!ot_v[k]) begin tag_new = ITAGW'(k); tag_free = 1'b1; end
    sys_fly = 1'b0; nice_out = |(ot_v & ot_nice); div_out = div_pend;
    l3 = '0; l3_a = '0; l3_b = '0;
    for (int i = 0; i < W; i++) begin
      if ((v_e1[i] && e1[i].u.is_sys) || (v_e2[i] && e2[i].u.is_sys) || (v_e3[i] && e3[i].u.is_sys)) sys_fly = 1'b1;
      if ((v_e1[i] && e1[i].u.is_nice) || (v_e2[i] && e2[i].u.is_nice) || (v_e3[i] && e3[i].u.is_nice)) nice_out = 1'b1;
      if ((v_e1[i] && e1[i].u.is_div) || (v_e2[i] && e2[i].u.is_div) || (v_e3[i] && e3[i].u.is_div)) div_out = 1'b1;
      if (ol3[i]) begin l3 = l3 | e3[i].u; l3_a = l3_a | e3[i].a; l3_b = l3_b | e3[i].b; end
    end
    if (sys_w) sys_fly = 1'b1;
    tag_room = room4(n_ot, lgq);
    sb_room  = room4(sb_n, stq);
    drained  = !(|v_e1) && !(|v_e2) && !(|v_e3) && !(|v_wb) && sb_n == 0 && n_ot == 0 && !lwb_v && !mq_v;
    mm_ok    = !mm_busy && sb_n == 0 && tag_free;
  end
  always_ff @(posedge clk) begin
    sys_w <= !rst && (v_e3[0] && e3[0].u.is_sys);
    sys_q <= !rst && sys_w;
  end
  // 已占 n 项（0..4），路上还有 f 里那么多，再来一条放得下吗
  function automatic logic room4(input logic [2:0] n, input logic [2:0] f);
    logic f1, f2, f3;                          // 路上至少 1、2、3 条
    f1 = |f; f2 = (f[0] & f[1]) | (f[0] & f[2]) | (f[1] & f[2]); f3 = &f;
    case (n) 3'd0: room4 = 1'b1; 3'd1: room4 = !f3; 3'd2: room4 = !f2; 3'd3: room4 = !f1; default: room4 = 1'b0; endcase
  endfunction
  // 各级有没有 store / 长指令（被取消的也先算上，最多多等几拍）
  always_ff @(posedge clk) begin
    logic si, li;
    si = 1'b0; li = 1'b0;
    for (int i = 0; i < W; i++) begin si = si | (issue[i] && win[i].is_store); li = li | (issue[i] && is_long(win[i])); end
    if (rst) begin stq <= '0; lgq <= '0; end
    else begin stq <= {stq[1:0], si}; lgq <= {lgq[1:0], li}; end
  end
  assign lwb_wr = lwb_v && !(v_wb[W-1] && wb_we[W-1]);
  always_ff @(posedge clk) begin
    if (rst) begin ot_v <= '0; div_pend <= 1'b0; div_req <= 1'b0; ot_nice <= '0; ot_we <= '0; n_ot <= '0; mq_v <= 1'b0; end
    else begin
      div_req <= long3 && l3.is_div;
      mq_v    <= mm_go;
      n_ot    <= n_ot + (ITAGW+1)'(long3 || mq_v) - (ITAGW+1)'(lwb_wr);
      if (long3 || mq_v) begin
        ot_v[tag_new]    <= 1'b1;
        ot_nice[tag_new] <= long3 && l3.is_nice;
        ot_we[tag_new]   <= long3 ? l3.rd_we : mq_we;
        ot_rd[tag_new]   <= long3 ? l3.rd : mq_rd;
      end
      if (long3 && l3.is_div) div_pend <= 1'b1;
      else if (div_ack) div_pend <= 1'b0;
      if (lwb_wr) ot_v[lwb_tag] <= 1'b0;
    end
    if (long3) begin div_a <= l3_a; div_b <= l3_b; div_f3 <= l3.f3; end
    if (long3 && l3.is_div) div_tag <= tag_new;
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
      if (mq_v) mm_req <= 1'b1;
      if (mm_ack) mm_done <= 1'b0;
      case (bst)
        B_IDLE:
          if (mm_req) begin bst <= B_RD; bus_req <= 1'b1; bus_we <= 1'b0; mm_req <= 1'b0; end
          else if (sb_n != 0 && sb[sb_h].io) begin bst <= B_WR; bus_req <= 1'b1; bus_we <= 1'b1; end
        B_RD: if (bus_ack) begin bst <= B_IDLE; bus_req <= 1'b0; mm_done <= 1'b1; end
        default: if (bus_ack) begin bst <= B_IDLE; bus_req <= 1'b0; end
      endcase
    end
    if (!mm_busy) begin mm_addr <= ad3; mm_f3 <= f33; end        // mq_v 那一拍 mm_busy 已经是 1，之后保持
    for (int i = 0; i < W; i++) if (v_e3[i] && e3[i].mm) begin mq_rd <= e3[i].u.rd; mq_we <= e3[i].u.rd_we; end
    if (mq_v) mm_tag <= tag_new;
    if (bst == B_RD && bus_ack) mm_data <= ld_ext(bus_rdata, mm_addr[1:0], mm_f3);
    if (bst == B_IDLE) begin
      bus_addr  <= mm_req ? mm_addr : {sb[sb_h].a, 2'b00};
      bus_wdata <= sb[sb_h].d;
      bus_wstrb <= sb[sb_h].m;
    end
  end
  assign mm_busy = mq_v || mm_req || bst != B_IDLE || mm_done;

  // NICE 请求队列：提交以后才发给协处理器，发之前等写缓冲排空
  typedef struct packed { logic [31:0] i, a, b; logic [ITAGW-1:0] t; } nq_t;
  nq_t [NTAG-1:0]   nq;
  logic [ITAGW-1:0] nq_h, nq_t_;
  logic [ITAGW:0]   nq_n;
  logic             nq_push, nq_pop;
  assign nq_push = long3 && l3.is_nice;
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
    if (long3) nq[nq_t_] <= '{i: l3.insn, a: l3_a, b: l3_b, t: tag_new};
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
    ev[0] <= (upd.v && upd.mis) || b3_jm;               // 分支、间接跳转猜错
    ev[1] <= win_v[0] && !issue[0];                   // 有指令但是发不出去
    ev[2] <= !win_v[0];                                 // 前端没有指令
    ev[3] <= upd.v;                                     // 提交的条件分支
  end
  // CSR 的写、异常入口、mret 都打一拍，在 WB 生效。CSR 指令和 mret 单独走，不会被取消
  logic        trap, trap_q, csr_we, mret_q;
  logic [5:0]  trap_cause, cause_q;
  logic [31:0] trap_pc, trap_tval, epc_q, tval_q, csr_wd3, csr_wd4;
  logic [11:0] csr_wa;
  always_comb begin
    logic older;
    older = 1'b0; trap = 1'b0; trap_cause = '0; trap_pc = '0; trap_tval = '0;
    for (int i = 0; i < W; i++) begin
      if (v_e3[i] && e3[i].kill && !older) begin trap = 1'b1; trap_cause = trap_cause | e3[i].u.cause; trap_pc = trap_pc | e3[i].u.pc; trap_tval = trap_tval | e3[i].r; end
      older = older | trig3[i];
    end
  end
  always_ff @(posedge clk) begin
    trap_q  <= trap && !rst;
    cause_q <= trap_cause; epc_q <= trap_pc; tval_q <= trap_tval;
    mret_q  <= !rst && v_e3[0] && !e3[0].kill && e3[0].u.is_sys && e3[0].u.insn == 32'h3020_0073;
    csr_we  <= !rst && v_e3[0] && !e3[0].kill && e3[0].u.is_sys && e3[0].u.insn[6:0] == 7'b1110011 && e3[0].u.f3 != 3'd0 && (e3[0].u.f3[1:0] == 2'd1 || e3[0].u.insn[19:15] != 0);
    csr_wa  <= e3[0].u.insn[31:20];
    csr_wd3 <= csr_wd2; csr_wd4 <= csr_wd3;
  end
  csr_unit u_csr (
    .clk, .rst, .ra(e2[0].u.insn[31:20]), .rd(csr_rd), .we(csr_we), .wa(csr_wa), .wd(csr_wd4),
    .trap(trap_q), .cause(cause_q), .epc(epc_q), .tval(tval_q), .mret(mret_q), .ncommit, .ev, .msip, .mtip, .meip, .mtime,
    .irq, .irq_cause, .mtvec, .mepc);

  // ============================================================ 仿真比对
  always_ff @(posedge clk) begin
    for (int i = 0; i < W; i++) begin
      trc[i].pc    <= e3[i].u.pc;
      trc[i].insn  <= e3[i].u.insn;
      trc[i].pend  <= e3[i].lng || e3[i].mm;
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
