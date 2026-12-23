// TAGE 方向预测器。4 个 bank，每个 bank 管 pc[3:2] 相同的指令，一拍给出 4 条连续指令的预测。
// F0 给地址，F1 出"跳不跳"（块 RAM 同步读），F2 出训练时要用的信息（不急，晚一拍），训练在分支提交以后做。
module bpu_tage import rv_pkg::*; (
  input  logic              clk,
  input  logic [31:0]       pc,              // F0 的取指地址
  input  hist_t             hist,
  input  logic [3:0]        br, jmp,         // F1，按 bank 排：预译码看到的分支、直接或间接跳转
  input  logic [1:0]        slot,            // F1：包里的第 0 条在哪个 bank
  output logic [3:0]        tk,              // F1，按 bank 排：这条会跳走（跳转，或者预测会跳的分支）
  output logic [3:0]        tko,             // 同上，按程序顺序排
  output bpmeta_t [3:0]     meta,            // F2：按 bank 排
  input  bpupd_t            upd,
  input  logic              upd_ok           // upd 的下一拍：确实提交了
);
  // ---- 训练：打一拍，算下标和新值，再打一拍，写表 ----
  bpupd_t u;
  logic   uv;
  always_ff @(posedge clk) u <= upd;
  assign uv = u.v & upd_ok;
  logic [27:0] ublk;
  logic        up;                           // 当时的预测
  logic [2:0]  nctr;
  logic [1:0]  nbase;
  logic [TNT-1:0] we_ctr, we_u, new_u, alloc;
  // 要写什么算好以后再打一拍才写：写使能要带动很多分布式 RAM，不让它和"提交了没有"连成一条长路
  logic [TNT-1:0] w_ctr, w_u, w_nu, w_al;
  logic           w_b, w_tk;
  logic [3:0]     w_sel;
  logic [2:0]     w_nc;
  logic [1:0]     w_nb;
  logic [BIDX-1:0] w_bi;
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
        we_ctr[t] = uv;
        we_u[t]   = uv & (u.meta.alt != up);
        new_u[t]  = (up == u.taken);
      end else if (2'(t + 1) > u.meta.prov && uv && up != u.taken) begin
        if (!u.meta.u[t] && !found) begin found = 1'b1; alloc[t] = 1'b1; we_u[t] = 1'b1; end
      end
    end
    if (uv && up != u.taken && !found)      // 没有空位：把更长的表都老化
      for (int t = 0; t < TNT; t++) if (2'(t + 1) > u.meta.prov) we_u[t] = 1'b1;
  end

  logic [TIDX-1:0] widx [TNT], w_ix [TNT];
  logic [TTAG-1:0] wtag [TNT], w_tg [TNT];
  always_ff @(posedge clk) begin
    w_ctr <= we_ctr; w_u <= we_u; w_nu <= new_u; w_al <= alloc; w_nc <= nctr; w_nb <= nbase; w_tk <= u.taken;
    w_b   <= uv && u.meta.prov == 0; w_bi <= ublk[BIDX-1:0]; w_sel <= 4'd1 << u.pc[3:2];
    for (int t = 0; t < TNT; t++) begin w_ix[t] <= widx[t]; w_tg[t] <= wtag[t]; end
  end
  for (genvar t = 0; t < TNT; t++) begin : g_wh
    tage_hash #(.T(t)) u_h (.blk(ublk), .hist(u.hist), .idx(widx[t]), .tag(wtag[t]));
  end

  (* keep = "true" *) logic [3:0] pv, pu, pb;   // 每个 bank。pv：表 2 或表 1 命中；pu：它们说跳不跳；pb：表 0 或基础表说跳不跳
  for (genvar i = 0; i < 4; i++) begin : g_tko
    tk_sel u (.jmp, .br, .pv, .pu, .pb, .s(slot + 2'(i)), .y(tko[i]));
  end
  for (genvar b = 0; b < 4; b++) begin : g_bank
    logic [27:0] blk;
    assign blk = {pc[31:PKB], pc[PKB-1:4] + (PKB-4)'(2'(b) < pc[3:2])};   // 取指包跨 16 字节边界时，前面的 bank 用下一块（不会跨 2**PKB）

    logic [1:0] base [0:(1<<BIDX)-1];
    logic [1:0] base_q;
    initial for (int i = 0; i < (1<<BIDX); i++) base[i] = 2'b01;
    always_ff @(posedge clk) begin
      base_q <= base[blk[BIDX-1:0]];
      if (w_b && w_sel[b]) base[w_bi] <= w_nb;
    end

    localparam int NG = (TTAG + 2) / 3;
    (* keep = "true" *) logic [TNT-1:0][NG-1:0] g;        // 标签每 3 位一组比较，正好一级
    logic [TNT-1:0]  uq, hit_r;
    logic [2:0]      cq [TNT];
    logic [2:0]      cq_r [TNT];
    logic [1:0]      base_r;
    for (genvar t = 0; t < TNT; t++) begin : g_tab
      (* ram_style = "block" *) logic [TTAG+2:0] tab [0:(1<<TIDX)-1];
      (* ram_style = "distributed" *) logic ub [0:(1<<TIDX)-1];
      logic [TTAG+2:0] q;
      logic [TTAG-1:0] tag_q, rtag;
      logic [TIDX-1:0] ridx, ridx_q;
      logic            u_q;
      tage_hash #(.T(t)) u_h (.blk, .hist, .idx(ridx), .tag(rtag));
      initial for (int i = 0; i < (1<<TIDX); i++) begin tab[i] = '0; ub[i] = 1'b0; end
      always_ff @(posedge clk) begin
        q <= tab[ridx];
        if (w_sel[b] && (w_ctr[t] || w_al[t])) tab[w_ix[t]] <= {w_tg[t], w_al[t] ? (w_tk ? 3'b000 : 3'b111) : w_nc};
      end
      always_ff @(posedge clk) begin
        tag_q  <= rtag;
        ridx_q <= ridx;
        u_q    <= ub[ridx_q];                  // "有用"位只有训练用，F1 再读
        if (w_sel[b] && w_u[t]) ub[w_ix[t]] <= w_nu[t];
      end
      for (genvar k = 0; k < NG; k++) begin : g_cmp
        localparam int N = (k + 1) * 3 > TTAG ? TTAG - k * 3 : 3;
        assign g[t][k] = q[3 + 3*k +: N] == tag_q[3*k +: N];
      end
      assign cq[t]  = q[2:0];
      assign uq[t]  = u_q;
    end

    // 跳不跳：块 RAM 出来已经过了 2.5 ns，从这里到结果只有 3 级（比较 → 选哪张表 → 和指令类型合并，同时转成程序顺序）。表 2 最优先。
    // 指令是不是分支来自取指 RAM，离得更远，所以放在最后一级
    assign pv[b] = &g[2] || &g[1];
    assign pu[b] = &g[2] ? ~cq[2][2] : ~cq[1][2];
    assign pb[b] = &g[0] ? ~cq[0][2] : base_q[1];
    assign tk[b] = jmp[b] | (br[b] & (pv[b] ? pu[b] : pb[b]));
    always_ff @(posedge clk) begin
      for (int t = 0; t < TNT; t++) begin hit_r[t] <= &g[t]; cq_r[t] <= cq[t]; end
      base_r <= base_q;
    end

    always_comb begin
      logic p;                                 // 目前为止的预测
      p            = base_r[1];
      meta[b].alt  = base_r[1];
      meta[b].prov = 2'd0;
      meta[b].ctr  = {1'b0, base_r};
      meta[b].u    = uq;
      for (int t = 0; t < TNT; t++) if (hit_r[t]) begin
        meta[b].alt  = p;
        p            = ~cq_r[t][2];
        meta[b].prov = 2'(t + 1);
        meta[b].ctr  = cq_r[t];
      end
    end
  end
endmodule

// 最后一级：每个 bank 的"跳不跳"（5 输入，一个 LUT），再 4 选 1（同一个 slice 里的 F7、F8 选择器，几乎不占延迟）。保持层次，不和别处共用 LUT
(* keep_hierarchy = "yes" *)
module tk_sel (input logic [3:0] jmp, br, pv, pu, pb, input logic [1:0] s, output logic y);
  logic [3:0] t;
  assign t = jmp | (br & ((pv & pu) | (~pv & pb)));
`ifdef SYNTHESIS
  logic a, b;
  MUXF7 u0 (.I0(t[0]), .I1(t[1]), .S(s[0]), .O(a));
  MUXF7 u1 (.I0(t[2]), .I1(t[3]), .S(s[0]), .O(b));
  MUXF8 u2 (.I0(a), .I1(b), .S(s[1]), .O(y));
`else
  assign y = t[s];
`endif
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
