// W 写 2W 读的寄存器堆：每个写口一份分布式 RAM，再用一张"最后是谁写的"表选
module regfile import rv_pkg::*; (
  input  logic                    clk,
  input  logic [W-1:0]            we,
  input  logic [W-1:0][4:0]       wa,
  input  logic [W-1:0][31:0]      wd,
  input  logic [2*W-1:0][4:0]     ra,
  output logic [2*W-1:0][31:0]    rd
);
  logic [31:0][CW-1:0] lvt;
  logic [W-1:0][2*W-1:0][31:0] q;
  initial lvt = '0;
  always_ff @(posedge clk)
    for (int i = 0; i < W; i++) if (we[i]) lvt[wa[i]] <= CW'(i);      // 后面的口更年轻，后赋值的赢
  for (genvar w = 0; w < W; w++) begin : g_w
    for (genvar r = 0; r < 2*W; r++) begin : g_r
      (* ram_style = "distributed" *) logic [31:0] mem [0:31];
      initial for (int i = 0; i < 32; i++) mem[i] = '0;
      always_ff @(posedge clk) if (we[w]) mem[wa[w]] <= wd[w];
      assign q[w][r] = mem[ra[r]];
    end
  end
  always_comb for (int r = 0; r < 2*W; r++) begin
    rd[r] = q[0][r];
    for (int w = 1; w < W; w++) if (lvt[ra[r]] == CW'(w)) rd[r] = q[w][r];
  end
endmodule
