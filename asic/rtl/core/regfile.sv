// W 写 2W 读的寄存器堆，流片版：31 个 32 位触发器，端口和时序同 FPGA 版（异步读，同一拍写同一个寄存器时编号大的口算数）
module regfile import rv_pkg::*; (
  input  logic                    clk,
  input  logic [W-1:0]            we,
  input  logic [W-1:0][4:0]       wa,
  input  logic [W-1:0][31:0]      wd,
  input  logic [2*W-1:0][4:0]     ra,
  input  logic [2*W-1:0]          en,
  output logic [2*W-1:0][31:0]    rd,
  input  logic [W-1:0]            enb,
  output logic [W-1:0][31:0]      rdb
);
  logic [31:1][31:0] r;
  logic [31:0][31:0] v;                          // v[0] 固定是 0
  assign v = {r, 32'd0};
`ifdef SIM_RF0                                    // 只给仿真用：参考模型的寄存器从 0 开始。复位的 5 拍里流水线的垃圾可能写进来，这时压住
  logic [2:0] c = '0;
  always_ff @(posedge clk) if (c != 3'd5) c <= c + 3'd1;
  wire hold0 = c != 3'd5;
`else
  wire hold0 = 1'b0;
`endif
  for (genvar i = 1; i < 32; i++) begin : g_r
    logic        e;
    logic [31:0] d;
    always_comb begin
      e = 1'b0; d = '0;
      for (int w = 0; w < W; w++) if (we[w] && wa[w] == 5'(i)) begin e = 1'b1; d = wd[w]; end
    end
    always_ff @(posedge clk) if (hold0) r[i] <= '0; else if (e) r[i] <= d;
  end
  for (genvar p = 0; p < 2*W; p++) begin : g_p
    logic [31:0] q;
    assign q     = v[ra[p]];
    assign rd[p] = q & {32{en[p]}};
    if (p % 2 == 0) begin : g_b assign rdb[p/2] = q & {32{enb[p/2]}}; end
  end
endmodule
