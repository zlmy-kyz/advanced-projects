// M 模式的 CSR、异常入口和计数器。E2 读，E3 写（CSR 指令单独走，前后都没有别的指令）
module csr_unit import rv_pkg::*; (
  input  logic        clk, rst,
  input  logic [11:0] ra,
  output logic [31:0] rd,
  input  logic        we,
  input  logic [11:0] wa,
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
  logic        mie_g, mpie, e_ms, e_mt, e_me, inh_cy, inh_ir, wr_ir;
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
  always_comb begin
    rd = '0;
    case (ra)
      12'h300: rd = {19'd0, 2'b11, 3'd0, mpie, 3'd0, mie_g, 3'd0};
      12'h301: rd = 32'h4000_1102;
      12'h304: rd = {20'd0, e_me, 3'd0, e_mt, 3'd0, e_ms, 3'd0};
      12'h305: rd = mtvec;
      12'h320: rd = {29'd0, inh_ir, 1'b0, inh_cy};
      12'h340: rd = mscratch;
      12'h341: rd = mepc;
      12'h342: rd = mcause_v;
      12'h343: rd = mtval_v;
      12'h344: rd = mip;
      12'hB00, 12'hC00: rd = mcycle[31:0];
      12'hB80, 12'hC80: rd = mcycle[63:32];
      12'hB02, 12'hC02: rd = minstret[31:0];
      12'hB82, 12'hC82: rd = minstret[63:32];
      12'hC01: rd = mtime[31:0];
      12'hC81: rd = mtime[63:32];
      12'hB03: rd = hpm[0][31:0]; 12'hB04: rd = hpm[1][31:0]; 12'hB05: rd = hpm[2][31:0]; 12'hB06: rd = hpm[3][31:0];
      12'hB83: rd = 32'(hpm[0][39:32]); 12'hB84: rd = 32'(hpm[1][39:32]); 12'hB85: rd = 32'(hpm[2][39:32]); 12'hB86: rd = 32'(hpm[3][39:32]);
      default: rd = '0;
    endcase
  end
  always_ff @(posedge clk) begin
    if (rst) begin
      mie_g <= 0; mpie <= 0; e_ms <= 0; e_mt <= 0; e_me <= 0; inh_cy <= 0; inh_ir <= 0; wr_ir <= 0;
      mscratch <= '0; mepc <= '0; mcause_r <= '0; mtval_v <= '0; mtvec <= '0;
      mcycle <= '0; minstret <= '0; hpm <= '0;
    end else begin
      wr_ir <= we && (wa == 12'hB02 || wa == 12'hB82);                 // 写 minstret 的那条指令自己不计数
      if (!inh_cy) mcycle <= mcycle + 64'd1;
      if (!inh_ir && !wr_ir) minstret <= minstret + 64'(ncommit);
      for (int i = 0; i < 4; i++) if (ev[i]) hpm[i] <= hpm[i] + 40'd1;
      if (trap) begin
        mepc <= epc; mcause_r <= cause; mtval_v <= tval; mpie <= mie_g; mie_g <= 1'b0;
      end else if (mret) begin
        mie_g <= mpie; mpie <= 1'b1;
      end else if (we) case (wa)
        12'h300: begin mie_g <= wd[3]; mpie <= wd[7]; end
        12'h304: begin e_ms <= wd[3]; e_mt <= wd[7]; e_me <= wd[11]; end
        12'h305: mtvec <= {wd[31:2], 1'b0, wd[0]};
        12'h320: begin inh_cy <= wd[0]; inh_ir <= wd[2]; end
        12'h340: mscratch <= wd;
        12'h341: mepc <= {wd[31:2], 2'b00};
        12'h342: mcause_r <= {wd[31], wd[4:0]};
        12'h343: mtval_v <= wd;
        12'hB00: mcycle[31:0] <= wd;
        12'hB80: mcycle[63:32] <= wd;
        12'hB02: minstret[31:0] <= wd;
        12'hB82: minstret[63:32] <= wd;
        12'hB03: hpm[0] <= {8'd0, wd}; 12'hB04: hpm[1] <= {8'd0, wd}; 12'hB05: hpm[2] <= {8'd0, wd}; 12'hB06: hpm[3] <= {8'd0, wd};
        default: ;
      endcase
    end
  end
endmodule
