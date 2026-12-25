// 单口 SRAM 的统一外壳：综合时换成 IHP 的宏，仿真用行为模型。写的那一拍 q 没有意义（仿真给乱码）
module sram_1p #(parameter int AW = 9, parameter int DW = 32) (
  input  logic          clk, en, we,
  input  logic [AW-1:0] a,
  input  logic [DW-1:0] d, bm,                 // bm：按位写使能
  output logic [DW-1:0] q
);
`ifdef SYNTHESIS
  if (AW == 10 && DW == 32) begin : g_1024x32
    RM_IHPSG13_1P_1024x32_c2_bm_bist u (.A_CLK(clk), .A_MEN(en), .A_WEN(we), .A_REN(!we), .A_ADDR(a), .A_DIN(d), .A_DLY(1'b1), .A_DOUT(q), .A_BM(bm),
      .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0), .A_BIST_ADDR('0), .A_BIST_DIN('0), .A_BIST_BM('0));
  end else if (AW == 9 && DW == 32) begin : g_512x32
    RM_IHPSG13_1P_512x32_c2_bm_bist u (.A_CLK(clk), .A_MEN(en), .A_WEN(we), .A_REN(!we), .A_ADDR(a), .A_DIN(d), .A_DLY(1'b1), .A_DOUT(q), .A_BM(bm),
      .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0), .A_BIST_ADDR('0), .A_BIST_DIN('0), .A_BIST_BM('0));
  end else if (AW == 8 && DW == 16) begin : g_256x16
    RM_IHPSG13_1P_256x16_c2_bm_bist u (.A_CLK(clk), .A_MEN(en), .A_WEN(we), .A_REN(!we), .A_ADDR(a), .A_DIN(d), .A_DLY(1'b1), .A_DOUT(q), .A_BM(bm),
      .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0), .A_BIST_ADDR('0), .A_BIST_DIN('0), .A_BIST_BM('0));
  end else begin : g_bad $error("没有这个尺寸的宏"); end
`else
  logic [DW-1:0] mem [0:(1<<AW)-1];
  always_ff @(posedge clk) begin
    q <= en && !we ? mem[a] : DW'(64'h5A5A_A5A5_C3C3_3C3C);
    if (en && we) mem[a] <= (mem[a] & ~bm) | (d & bm);
  end
`endif
endmodule
