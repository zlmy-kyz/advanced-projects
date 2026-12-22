// TAGE 方向预测器。4 个 bank，每个 bank 管 pc[3:2] 相同的指令，一拍给出 4 条连续指令的预测。
// 第 0 拍给地址，第 1 拍出结果（块 RAM 同步读），训练在分支提交以后做。
module bpu_tage import rv_pkg::*; (
  input  logic              clk,
  input  logic [31:0]       pc,              // F0 的取指地址
  input  hist_t             hist,
  output logic [3:0]        pred,            // F1：按 bank 排
  output bpmeta_t [3:0]     meta,
  input  bpupd_t            upd
);
  // ---- 训练：先打一拍，再算下标、写表 ----
  bpupd_t u;
  always_ff @(posedge clk) u <= upd;
  logic [27:0] ublk;
  logic        up;                           // 当时的预测
  logic [2:0]  nctr;
  logic [1:0]  nbase;
  logic [TNT-1:0] we_ctr, we_u, new_u, alloc;
  logic        found;
  assign ublk = u.pc[31:4];
  always_comb begin
    up    = (u.meta.prov == 0) ? u.meta.ctr[1] : ~u.meta.ctr[2];   // 带标签的计数器：补码，符号位 0 = 跳
    nctr  = u.meta.ctr;
    if (u.taken) begin if (u.meta.ctr != 3'b011) nctr = u.meta.ctr + 3'd1; end
    else         begin if (u.meta.ctr != 3'b100) nctr = u.meta.ctr - 3'd1; end
    nbase = u.meta.ctr[1:0];
    if (u.taken) begin if (nbase != 2'b11) nbase = nbase + 2'd1; end
    else         begin if (nbase != 2'b00) nbase = nbase - 2'd1; end
    we_ctr = '0; we_u = '0; new_u = '0; alloc = '0; found = 1'b0;
    for (int t = 0; t < TNT; t++) begin
      if (u.meta.prov == 2'(t + 1)) begin
        we_ctr[t] = u.v;
        we_u[t]   = u.v & (u.meta.alt != up);
        new_u[t]  = (up == u.taken);
      end else if (2'(t + 1) > u.meta.prov && u.v && up != u.taken) begin
        if (!u.meta.u[t] && !found) begin found = 1'b1; alloc[t] = 1'b1; we_u[t] = 1'b1; end
      end
    end
    if (u.v && up != u.taken && !found)      // 没有空位：把更长的表都老化
      for (int t = 0; t < TNT; t++) if (2'(t + 1) > u.meta.prov) we_u[t] = 1'b1;
  end

  logic [TIDX-1:0] widx [TNT];
  logic [TTAG-1:0] wtag [TNT];
  for (genvar t = 0; t < TNT; t++) begin : g_wh
    tage_hash #(.T(t)) u_h (.blk(ublk), .hist(u.hist), .idx(widx[t]), .tag(wtag[t]));
  end

  for (genvar b = 0; b < 4; b++) begin : g_bank
    logic [27:0] blk;
    logic        sel;
    assign blk = pc[31:4] + 28'(2'(b) < pc[3:2]);   // 取指包跨 16 字节边界时，前面的 bank 用下一块
    assign sel = u.pc[3:2] == 2'(b);

    logic [1:0] base [0:(1<<BIDX)-1];
    logic [1:0] base_q;
    initial for (int i = 0; i < (1<<BIDX); i++) base[i] = 2'b01;
    always_ff @(posedge clk) begin
      base_q <= base[blk[BIDX-1:0]];
      if (u.v && sel && u.meta.prov == 0) base[ublk[BIDX-1:0]] <= nbase;
    end

    logic [TNT-1:0]  hit, uq;
    logic [2:0]      cq [TNT];
    for (genvar t = 0; t < TNT; t++) begin : g_tab
      (* ram_style = "block" *) logic [TTAG+2:0] tab [0:(1<<TIDX)-1];
      (* ram_style = "distributed" *) logic ub [0:(1<<TIDX)-1];
      logic [TTAG+2:0] q;
      logic [TTAG-1:0] tag_q, rtag;
      logic [TIDX-1:0] ridx;
      logic            u_q;
      tage_hash #(.T(t)) u_h (.blk, .hist, .idx(ridx), .tag(rtag));
      initial for (int i = 0; i < (1<<TIDX); i++) begin tab[i] = '0; ub[i] = 1'b0; end
      always_ff @(posedge clk) begin
        q <= tab[ridx];
        if (sel && (we_ctr[t] || alloc[t])) tab[widx[t]] <= {wtag[t], alloc[t] ? (u.taken ? 3'b000 : 3'b111) : nctr};
      end
      always_ff @(posedge clk) begin
        tag_q <= rtag;
        u_q   <= ub[ridx];
        if (sel && we_u[t]) ub[widx[t]] <= new_u[t];
      end
      assign hit[t] = q[TTAG+2:3] == tag_q;
      assign cq[t]  = q[2:0];
      assign uq[t]  = u_q;
    end

    always_comb begin
      pred[b]      = base_q[1];
      meta[b].alt  = base_q[1];
      meta[b].prov = 2'd0;
      meta[b].ctr  = {1'b0, base_q};
      meta[b].u    = uq;
      for (int t = 0; t < TNT; t++) if (hit[t]) begin
        meta[b].alt  = pred[b];
        pred[b]      = ~cq[t][2];
        meta[b].prov = 2'(t + 1);
        meta[b].ctr  = cq[t];
      end
    end
  end
endmodule

// 第 T 张表的下标和标签：指令地址和不同长度的历史异或。blk = 指令地址 [31:4]
module tage_hash import rv_pkg::*; #(parameter int T = 0) (
  input  logic [27:0]     blk,
  input  hist_t           hist,
  output logic [TIDX-1:0] idx,
  output logic [TTAG-1:0] tag
);
  localparam int N = hlen(T);
  logic [TIDX-1:0] fi, bi;
  logic [TTAG-1:0] f1, f2;
  for (genvar b = 0; b < TIDX; b++) begin : g_i
    localparam hist_t M = fold_mask(N, TIDX, b);
    assign fi[b] = ^(hist & M);
    assign bi[b] = blk[TIDX - T + b];
  end
  for (genvar b = 0; b < TTAG; b++) begin : g_t
    localparam hist_t M1 = fold_mask(N, TTAG, b);
    localparam hist_t M2 = b == 0 ? '0 : fold_mask(N, TTAG - 1, b - 1);
    assign f1[b] = ^(hist & M1);
    assign f2[b] = ^(hist & M2);
  end
  assign idx = blk[TIDX-1:0] ^ bi ^ fi;
  assign tag = blk[TTAG-1:0] ^ f1 ^ f2;
endmodule
