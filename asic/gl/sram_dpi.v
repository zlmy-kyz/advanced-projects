// SRAM models for netlist simulation: contents live in the C++ testbench so programs can be loaded directly
module RM_IHPSG13_1P_1024x32_c2_bm_bist (input A_CLK, A_MEN, A_WEN, A_REN, input [9:0] A_ADDR, input [31:0] A_DIN, input A_DLY, output reg [31:0] A_DOUT, input [31:0] A_BM,
  input A_BIST_CLK, A_BIST_EN, A_BIST_MEN, A_BIST_WEN, A_BIST_REN, input [9:0] A_BIST_ADDR, input [31:0] A_BIST_DIN, A_BIST_BM);
  import "DPI-C" function int sram_new(input string n, input int w); import "DPI-C" function int sram_rd(input int id, input int a); import "DPI-C" function void sram_wr(input int id, input int a, input int d, input int m);
  int id; initial id = sram_new($sformatf("%m"), 1024);
  always @(posedge A_CLK) if (A_MEN) begin if (A_WEN) sram_wr(id, {22'd0, A_ADDR}, A_DIN, A_BM); if (A_REN) A_DOUT <= sram_rd(id, {22'd0, A_ADDR}); end
  always @(posedge A_CLK) if (A_BIST_EN) $error("BIST enabled");
endmodule
module RM_IHPSG13_1P_256x16_c2_bm_bist (input A_CLK, A_MEN, A_WEN, A_REN, input [7:0] A_ADDR, input [15:0] A_DIN, input A_DLY, output reg [15:0] A_DOUT, input [15:0] A_BM,
  input A_BIST_CLK, A_BIST_EN, A_BIST_MEN, A_BIST_WEN, A_BIST_REN, input [7:0] A_BIST_ADDR, input [15:0] A_BIST_DIN, A_BIST_BM);
  reg [15:0] mem [0:255];
  always @(posedge A_CLK) if (A_MEN) begin if (A_WEN) mem[A_ADDR] <= (mem[A_ADDR] & ~A_BM) | (A_DIN & A_BM); if (A_REN) A_DOUT <= mem[A_ADDR]; end
endmodule
