// 取指前端：F0 给地址 → F1 块 RAM 出指令 → F2 看指令、定下一个地址 → 取指缓冲
//   F0：下一地址预测器（NLP）当拍猜出下一个取指地址，猜对就没有空拍
//   F2：用指令内容、TAGE 和返回地址栈算出准确的预测，和 F0 猜的不一样就改道（损失 2 拍）
// 一次取 4 条连续的指令，起始地址不需要对齐。
module ifu import rv_pkg::*; #(parameter logic [31:0] RESET_PC = RAM_BASE) (
  input  logic                    clk, rst,
  output logic [3:0][RAM_AW-5:0]  im_addr,
  input  logic [3:0][31:0]        im_rdata,
  // 后端改道
  input  logic                    redir_v,
  input  logic [31:0]             redir_pc,
  input  logic                    redir_fix,      // 同时恢复历史和返回地址栈
  input  hist_t                   redir_hist,
  input  logic [RASW-1:0]         redir_ras,
  // FTQ 读口
  input  logic [PKTW-1:0]         ftq_ra0, ftq_ra1,
  output ftq_t                    ftq_rd0, ftq_rd1,
  // 训练
  input  bpupd_t                  upd,
  input  logic                    nlp_we,         // jalr 猜错目标时更新 NLP
  input  logic [NLPW+NLPT-1:0]    nlp_wkey,
  input  logic [1:0]              nlp_wslot,
  input  logic [31:0]             nlp_wtgt,
  // 送给发射窗口（已经译码）
  output logic [W-1:0]            id_v,
  output uop_t [W-1:0]            id_u,
  input  logic [W:0]              kiss,           // 独热：后端这拍发射了几条
  input  logic [W:0][CW-1:0]      tk_k            // 对应拿走几条
);
  typedef struct packed { logic hit; logic [1:0] slot; logic [31:0] tgt; } nlp_t;

  // ================= F0 =================
  logic [31:0] pc0;
  hist_t       hist0;
  logic        go;                            // 缓冲有空位才取
  nlp_t        n0;
  logic        ovr;                           // F2 改道
  logic [31:0] npc2;
  hist_t       hist2n;

  (* ram_style = "distributed" *) logic [NLPT+34-1:0] nlp [0:(1<<NLPW)-1];   // {有效, 标签, slot, 目标[31:2]…}
  initial for (int i = 0; i < (1<<NLPW); i++) nlp[i] = '0;
  logic [NLPT+34-1:0] nr;
  assign nr      = nlp[pc0[2 +: NLPW]];
  assign n0.hit  = nr[NLPT+33] && nr[NLPT+32 -: NLPT] == pc0[2+NLPW +: NLPT];
  assign n0.slot = nr[32:31];
  assign n0.tgt  = {nr[29:0], 2'b00};

  for (genvar b = 0; b < 4; b++) begin : g_ia
    assign im_addr[b] = pc0[RAM_AW-1:4] + (RAM_AW-4)'(2'(b) < pc0[3:2]);
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      pc0 <= RESET_PC; hist0 <= '0;
    end else if (redir_v) begin
      pc0 <= redir_pc;
      if (redir_fix) hist0 <= redir_hist;
    end else if (ovr) begin
      pc0 <= npc2; hist0 <= hist2n;
    end else if (go) begin
      pc0 <= n0.hit ? n0.tgt : pc0 + 32'd16;
      if (n0.hit) hist0 <= hist_push(hist0, pc0 + {28'd0, n0.slot, 2'b00}, n0.tgt);
    end
  end

  // ================= F1 =================
  logic        v1;
  logic [31:0] pc1;
  hist_t       hist1;
  nlp_t        n1;
  always_ff @(posedge clk) begin
    v1    <= go && !redir_v && !ovr && !rst;
    pc1   <= pc0;
    hist1 <= hist0;
    n1    <= n0;
  end
  logic    [3:0] tp;
  bpmeta_t [3:0] tm;
  // 按 bank 预译码：分支、jal、jalr、是不是调用、是不是返回
  logic [3:0] pbr, pjal, pjalr, plk, prt, ptk;
  always_comb for (int b = 0; b < 4; b++) begin
    pbr[b]   = im_rdata[b][6:0] == 7'b1100011;
    pjal[b]  = im_rdata[b][6:0] == 7'b1101111;
    pjalr[b] = im_rdata[b][6:0] == 7'b1100111;
    plk[b]   = im_rdata[b][11:7] == 5'd1 || im_rdata[b][11:7] == 5'd5;
    prt[b]   = im_rdata[b][19:15] == 5'd1 || im_rdata[b][19:15] == 5'd5;
    ptk[b]   = pjal[b] | pjalr[b] | (pbr[b] & tp[b]);
  end
  bpu_tage u_tage (.clk, .pc(pc0), .hist(hist0), .pred(tp), .meta(tm), .upd);

  // ================= F2 =================
  logic              v2;
  logic [3:0][31:0]  pcs2, ins2;
  logic [31:0]       pc2p16;
  hist_t             hist2;
  nlp_t              n2;
  logic [3:0]        jalr2, tk2, lk2, rt2, end2;    // end2：包在这一条结束（跳转，或者取指地址越界）
  bpmeta_t [3:0]     tm2;
  logic              fault2;
  logic [NLPW+NLPT-1:0] key2;
  always_ff @(posedge clk) begin
    v2     <= v1 && !redir_v && !ovr && !rst;
    hist2  <= hist1;
    n2     <= n1;
    key2   <= pc1[2 +: NLPW+NLPT];
    fault2 <= pc1[31:RAM_AW] != RAM_BASE[31:RAM_AW];
    pc2p16 <= pc1 + 32'd16;
    for (int i = 0; i < 4; i++) begin
      pcs2[i] <= {pc1[31:2] + 30'(i), 2'b00};
      ins2[i] <= im_rdata[2'(pc1[3:2] + 2'(i))];
      jalr2[i] <= pjalr[2'(pc1[3:2] + 2'(i))];
      tk2[i]  <= ptk[2'(pc1[3:2] + 2'(i))];
      end2[i] <= ptk[2'(pc1[3:2] + 2'(i))] || pc1[31:RAM_AW] != RAM_BASE[31:RAM_AW];
      lk2[i]  <= plk[2'(pc1[3:2] + 2'(i))] && !pbr[2'(pc1[3:2] + 2'(i))];
      rt2[i]  <= prt[2'(pc1[3:2] + 2'(i))] && pjalr[2'(pc1[3:2] + 2'(i))] && !plk[2'(pc1[3:2] + 2'(i))];
      tm2[i]  <= tm[2'(pc1[3:2] + 2'(i))];
    end
  end

  logic [3:0][31:0]  tgt2, imm2;
  logic [RASW-1:0]   ras_p;
  logic [31:0]       ras [0:(1<<RASW)-1];
  logic [31:0]       ras_top;
  logic              any2;
  logic [1:0]        s2;
  logic [31:0]       ftgt;
  logic              link2, ret2;
  logic [2:0]        num2;
  logic [3:0]        same;                      // 每个位置的目标和 NLP 猜的一样
  // a + b == k，不用算出和：每一位只看相邻两位
  function automatic logic sum_eq(input logic [31:0] a, input logic [31:0] b, input logic [31:0] k);
    logic [31:0] x, c;
    x = a ^ b ^ k;
    c = {(a[30:0] & b[30:0]) | ((a[30:0] | b[30:0]) & ~k[30:0]), 1'b0};
    sum_eq = x == c;
  endfunction
  assign ras_top = ras[RASW'(ras_p - 1'b1)];
  always_comb begin
    for (int i = 0; i < 4; i++) begin
      if (ins2[i][2])                          // jal / auipc（分支的 [2] 是 0）
        imm2[i] = ins2[i][3] ? {{12{ins2[i][31]}}, ins2[i][19:12], ins2[i][20], ins2[i][30:21], 1'b0} : {ins2[i][31:12], 12'd0};
      else
        imm2[i] = {{20{ins2[i][31]}}, ins2[i][7], ins2[i][30:25], ins2[i][11:8], 1'b0};
      tgt2[i]  = pcs2[i] + imm2[i];
      same[i]  = rt2[i] ? ras_top[31:2] == n2.tgt[31:2] : jalr2[i] ? 1'b1 : sum_eq(pcs2[i], imm2[i], n2.tgt);
    end
    any2 = |tk2 && !fault2;
    s2   = tk2[0] ? 2'd0 : tk2[1] ? 2'd1 : tk2[2] ? 2'd2 : 2'd3;
    link2 = lk2[s2];
    ret2  = rt2[s2];
    ftgt  = !jalr2[s2] ? tgt2[s2] : ret2 ? ras_top : (n2.hit && n2.slot == s2) ? n2.tgt : pc2p16;
    npc2  = any2 ? ftgt : pc2p16;
    num2  = fault2 ? 3'd1 : any2 ? {1'b0, s2} + 3'd1 : 3'd4;
    ovr   = v2 && (any2 ? !(n2.hit && s2 == n2.slot && same[n2.slot]) : n2.hit);
    hist2n = any2 ? hist_push(hist2, pcs2[s2], ftgt) : hist2;
  end

  // 返回地址栈：猜错时只恢复指针
  always_ff @(posedge clk) begin
    if (rst) ras_p <= '0;
    else if (redir_v) begin if (redir_fix) ras_p <= redir_ras; end
    else if (v2 && any2) begin
      if (link2) begin ras[ras_p] <= pcs2[s2] + 32'd4; ras_p <= ras_p + 1'b1; end
      else if (ret2) ras_p <= ras_p - 1'b1;
    end
  end

  // NLP 更新：F2 改道时记住正确的结果；jalr 的目标由后端告诉它
  logic                    nw;
  logic [NLPW+NLPT-1:0]    nk;
  logic [NLPT+34-1:0]      nd;
  always_ff @(posedge clk) begin
    nw <= nlp_we || (ovr && !redir_v);
    nk <= nlp_we ? nlp_wkey : key2;
    nd <= nlp_we ? {1'b1, nlp_wkey[NLPW +: NLPT], nlp_wslot, 1'b0, nlp_wtgt[31:2]}
                 : {any2, key2[NLPW +: NLPT], s2, 1'b0, ftgt[31:2]};
    if (nw) nlp[nk[NLPW-1:0]] <= nd;
  end

  // ================= FTQ =================
  logic [PKTW-1:0] pkt2;
  (* ram_style = "distributed" *) ftq_t ftq [0:(1<<PKTW)-1];
  always_ff @(posedge clk) begin
    if (rst) pkt2 <= '0;
    else if (v2) pkt2 <= pkt2 + 1'b1;
    if (v2) ftq[pkt2] <= '{hist: hist2, ras: ras_p, npc: npc2, key: key2};
  end
  assign ftq_rd0 = ftq[ftq_ra0];
  assign ftq_rd1 = ftq[ftq_ra1];

  // ================= 取指缓冲 =================
  // 4 个 bank 的循环队列。F2 的包总是写进去；队列空的时候译码直接拿 F2 的指令，头指针同时跳过它们
  fb_t  [3:0]         e2;
  uop_t [3:0]         u2;                       // F2 当拍译码，缓冲里存的是译码结果
  logic [FBW-1:0]     head, tail;
  logic [FBW:0]       occ;
  logic               empty;                    // occ == 0，单独存一位
  logic [W-1:0]       occ_ge;                   // occ > i
  (* max_fanout = 40 *) logic [3:0][FBW-3:0] rap;   // 每个 bank 的读地址（一位要带 200 多个 LUTRAM，让综合复制几份）
  always_comb for (int i = 0; i < 4; i++)
    e2[i] = '{pc: pcs2[i], insn: ins2[i], tgt: tgt2[i], pred: tk2[i], meta: tm2[i], pkt: pkt2, fault: fault2};

  for (genvar i = 0; i < 4; i++) begin : g_dec
    decoder u_dec (.e(e2[i]), .u(u2[i]));
  end

  uop_t [3:0] rq;                             // 每个 bank 从头指针往后读到的那一项
  for (genvar b = 0; b < 4; b++) begin : g_fb
    // 存成普通位向量：Vivado 2019.2 会把 struct 数组做成寄存器（Synth 8-5858），不理会 ram_style
    (* ram_style = "distributed" *) logic [$bits(uop_t)-1:0] mem [0:FB_N/4-1];
    logic [1:0] ws;
    logic [FBW-1:0] wa;
    assign ws = 2'(b) - tail[1:0];            // 这个 bank 存包里的第几条
    assign wa = tail + FBW'(ws);
    always_ff @(posedge clk) if (v2) mem[wa[FBW-1:2]] <= u2[ws];
    assign rq[b] = uop_t'(mem[rap[b]]);
  end
  always_comb for (int i = 0; i < W; i++) begin
    if (!empty) begin
      id_v[i] = occ_ge[i];
      id_u[i] = rq[2'(head[1:0] + 2'(i))];
    end else begin
      id_v[i] = v2 && !(|(end2 & ((4'd1 << i) - 4'd1)));
      id_u[i] = u2[i];
    end
  end
  // 拿走几条要等后端的发射结果（晚），所以先对每种可能各算一份，最后选
  logic [FBW:0]            occ_in;
  logic [W:0][FBW-1:0]     hk;
  logic [W:0][FBW:0]       ok;
  always_comb begin
    occ_in = occ + (v2 ? (FBW+1)'(num2) : '0);
    for (int k = 0; k <= W; k++) begin hk[k] = head + FBW'(tk_k[k]); ok[k] = occ_in - (FBW+1)'(tk_k[k]); end
  end
  always_ff @(posedge clk) begin
    if (rst || redir_v) begin head <= '0; tail <= '0; occ <= '0; empty <= 1'b1; occ_ge <= '0; rap <= '0; end
    else begin
      tail <= tail + (v2 ? FBW'(num2) : '0);
      for (int k = 0; k <= W; k++) if (kiss[k]) begin
        head  <= hk[k];
        occ   <= ok[k];
        empty <= ok[k] == 0;
        for (int i = 0; i < W; i++) occ_ge[i] <= ok[k] > (FBW+1)'(i);
        for (int b = 0; b < 4; b++) rap[b] <= hk[k][FBW-1:2] + (FBW-2)'(2'(b) < hk[k][1:0]);
      end
    end
  end
  assign go = ({1'b0, occ} + (v1 ? 6'd4 : 6'd0) + (v2 ? 6'd4 : 6'd0)) <= 6'(FB_N - 4);
endmodule
