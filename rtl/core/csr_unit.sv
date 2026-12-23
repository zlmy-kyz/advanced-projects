// M 模式的 CSR、异常入口和计数器。E1 译码地址，E2 读，E3 译码写地址，WB 写（CSR 指令单独走，前后都没有别的指令）
module csr_unit import rv_pkg::*; (
  input  logic        clk, rst,
  input  logic [11:0] ra,                    // E1 给地址，下一拍 rd 有效
  output logic [31:0] rd,
  input  logic        we,
  input  logic [11:0] wa,                    // 比 we 早一拍给
  input  logic [31:0] wd,
  input  logic        trap,
  input  logic [5:0]  cause,
  input  logic [31:0] epc, tval,
  input  logic        mret,
  input  logic [CW-1:0] ncommit,
  input  logic [3:0]  ev,                    // 性能事件 → mhpmcounter3..6
  input  logic        msip, mtip, meip,
  input  logic [63:0] mtime,
  output logic        irq,
  output logic [5:0]  irq_cause,
  output logic [31:0] mtvec, mepc
);
  logic        mie_g, mpie, e_ms, e_mt, e_me, inh_cy, inh_ir;
  logic [31:0] mscratch, mcause_v, mtval_v;
  logic [5:0]  mcause_r;
  logic [63:0] mcycle, minstret;
  logic [3:0][39:0] hpm;
  logic [31:0] mip;
  assign mip = {20'd0, meip, 3'd0, mtip, 3'd0, msip, 3'd0};
  assign mcause_v = {mcause_r[5], 26'd0, mcause_r[4:0]};
  // 中断请求打一拍，优先级：外部 > 软件 > 定时器
  always_ff @(posedge clk) begin
    irq <= !rst && mie_g && ((meip & e_me) | (msip & e_ms) | (mtip & e_mt)) && !we && !trap && !mret;
    irq_cause <= (meip & e_me) ? 6'd43 : (msip & e_ms) ? 6'd35 : 6'd39;
  end
  // 读：地址提前一拍译码成独热，读的那一拍只剩"与或"
  localparam int NR = 24;
  logic [NR-1:0]       sel;
  logic [NR-1:0][31:0] v;
  always_ff @(posedge clk) begin
    sel <= '0;
    case (ra)
      12'h300: sel[0] <= 1'b1;
      12'h301: sel[1] <= 1'b1;
      12'h304: sel[2] <= 1'b1;
      12'h305: sel[3] <= 1'b1;
      12'h320: sel[4] <= 1'b1;
      12'h340: sel[5] <= 1'b1;
      12'h341: sel[6] <= 1'b1;
      12'h342: sel[7] <= 1'b1;
      12'h343: sel[8] <= 1'b1;
      12'h344: sel[9] <= 1'b1;
      12'hB00, 12'hC00: sel[10] <= 1'b1;
      12'hB80, 12'hC80: sel[11] <= 1'b1;
      12'hB02, 12'hC02: sel[12] <= 1'b1;
      12'hB82, 12'hC82: sel[13] <= 1'b1;
      12'hC01: sel[14] <= 1'b1;
      12'hC81: sel[15] <= 1'b1;
      12'hB03: sel[16] <= 1'b1;
      12'hB04: sel[17] <= 1'b1;
      12'hB05: sel[18] <= 1'b1;
      12'hB06: sel[19] <= 1'b1;
      12'hB83: sel[20] <= 1'b1;
      12'hB84: sel[21] <= 1'b1;
      12'hB85: sel[22] <= 1'b1;
      12'hB86: sel[23] <= 1'b1;
      default: ;
    endcase
  end
  assign v[0] = {19'd0, 2'b11, 3'd0, mpie, 3'd0, mie_g, 3'd0};
  assign v[1] = 32'h4000_1102;
  assign v[2] = {20'd0, e_me, 3'd0, e_mt, 3'd0, e_ms, 3'd0};
  assign v[3] = mtvec;
  assign v[4] = {29'd0, inh_ir, 1'b0, inh_cy};
  assign v[5] = mscratch;
  assign v[6] = mepc;
  assign v[7] = mcause_v;
  assign v[8] = mtval_v;
  assign v[9] = mip;
  assign v[10] = mcycle[31:0];
  assign v[11] = mcycle[63:32];
  assign v[12] = minstret[31:0];
  assign v[13] = minstret[63:32];
  assign v[14] = mtime[31:0];
  assign v[15] = mtime[63:32];
  assign v[16] = hpm[0][31:0];
  assign v[17] = hpm[1][31:0];
  assign v[18] = hpm[2][31:0];
  assign v[19] = hpm[3][31:0];
  assign v[20] = 32'(hpm[0][39:32]);
  assign v[21] = 32'(hpm[1][39:32]);
  assign v[22] = 32'(hpm[2][39:32]);
  assign v[23] = 32'(hpm[3][39:32]);
  always_comb begin
    rd = '0;
    for (int i = 0; i < NR; i++) rd = rd | ({32{sel[i]}} & v[i]);
  end
  // 写地址提前一拍译码成独热
  typedef struct packed { logic ms, ie, tv, ih, sc, ep, ca, tl, cy, cyh, ir, irh; logic [3:0] hp; } wsel_t;
  wsel_t       ws;
  logic [CW-1:0] nc;                         // 上一拍提交了几条（不该计的是 0）
  always_ff @(posedge clk) begin
    ws <= '{ms: wa == 12'h300, ie: wa == 12'h304, tv: wa == 12'h305, ih: wa == 12'h320, sc: wa == 12'h340, ep: wa == 12'h341, ca: wa == 12'h342, tl: wa == 12'h343,
            cy: wa == 12'hB00, cyh: wa == 12'hB80, ir: wa == 12'hB02, irh: wa == 12'hB82, hp: {wa == 12'hB06, wa == 12'hB05, wa == 12'hB04, wa == 12'hB03}};
    nc <= (rst || inh_ir || (we && (ws.ir || ws.irh))) ? '0 : ncommit;   // 写 minstret 的那条指令自己不计数
  end
  always_ff @(posedge clk) begin
    if (rst) begin
      mie_g <= 0; mpie <= 0; e_ms <= 0; e_mt <= 0; e_me <= 0; inh_cy <= 0; inh_ir <= 0;
      mscratch <= '0; mepc <= '0; mcause_r <= '0; mtval_v <= '0; mtvec <= '0;
      mcycle <= '0; minstret <= '0; hpm <= '0;
    end else begin
      if (!inh_cy) mcycle <= mcycle + 64'd1;
      minstret <= minstret + 64'(nc);                    // 晚一拍计数。读它的 CSR 指令要等前面的全部做完才发射，那时已经计进去了
      for (int i = 0; i < 4; i++) if (ev[i]) hpm[i] <= hpm[i] + 40'd1;
      if (trap) begin
        mepc <= epc; mcause_r <= cause; mtval_v <= tval; mpie <= mie_g; mie_g <= 1'b0;
      end else if (mret) begin
        mie_g <= mpie; mpie <= 1'b1;
      end else if (we) begin
        if (ws.ms) begin mie_g <= wd[3]; mpie <= wd[7]; end
        if (ws.ie) begin e_ms <= wd[3]; e_mt <= wd[7]; e_me <= wd[11]; end
        if (ws.tv) mtvec <= {wd[31:2], 1'b0, wd[0]};
        if (ws.ih) begin inh_cy <= wd[0]; inh_ir <= wd[2]; end
        if (ws.sc) mscratch <= wd;
        if (ws.ep) mepc <= {wd[31:2], 2'b00};
        if (ws.ca) mcause_r <= {wd[31], wd[4:0]};
        if (ws.tl) mtval_v <= wd;
        if (ws.cy)  mcycle[31:0] <= wd;
        if (ws.cyh) mcycle[63:32] <= wd;
        if (ws.ir)  minstret[31:0] <= wd;
        if (ws.irh) minstret[63:32] <= wd;
        for (int i = 0; i < 4; i++) if (ws.hp[i]) hpm[i] <= {8'd0, wd};
      end
    end
  end
endmodule
