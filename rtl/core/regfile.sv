// W 写 2W 读的寄存器堆：每个写口一份分布式 RAM，真正的值是 W 份异或起来。
// 口 w 写的时候，写进"新值 异或 其他几份的旧值"，异或结果就是新值。读的时候不用查"最后是谁写的"，只要一级异或；
// 代价是写之前要先读其他几份，写回那一拍很空，来得及。
module regfile import rv_pkg::*; (
  input  logic                    clk,
  input  logic [W-1:0]            we,
  input  logic [W-1:0][4:0]       wa,
  input  logic [W-1:0][31:0]      wd,
  input  logic [2*W-1:0][4:0]     ra,
  input  logic [2*W-1:0]          en,           // 0：读出来是 0
  output logic [2*W-1:0][31:0]    rd,
  input  logic [W-1:0]            enb,          // 偶数读口（每条指令的第一个操作数）再送出一份，另有使能：给访存基址用，几个口直接相或就行
  output logic [W-1:0][31:0]      rdb
);
  logic [W-1:0][2*W-1:0][31:0] q;               // q[w][r]：第 w 份，读口 r
  logic [W-1:0][W-1:0][31:0]   qo;              // qo[w][v]：第 w 份里，口 v 要写的那一项的旧值
  logic [W-1:0]                wl;              // 同一拍写同一个寄存器时只算最年轻的（编号大的）口
  logic [W-1:0][31:0]          nd;
  (* keep = "true" *) logic [W-1:0][31:0] qb;    // 固定下来：异或和使能正好一个 LUT
  always_comb for (int w = 0; w < W; w++) begin
    wl[w] = we[w];
    for (int v = w + 1; v < W; v++) if (we[v] && wa[v] == wa[w]) wl[w] = 1'b0;
    nd[w] = wd[w];
    for (int v = 0; v < W; v++) if (v != w) nd[w] = nd[w] ^ qo[v][w];
  end
  for (genvar w = 0; w < W; w++) begin : g_w
    for (genvar r = 0; r < 2*W; r++) begin : g_r
      (* ram_style = "distributed" *) logic [31:0] mem [0:31];
      initial for (int i = 0; i < 32; i++) mem[i] = '0;
      always_ff @(posedge clk) if (wl[w]) mem[wa[w]] <= nd[w];
      assign q[w][r] = mem[ra[r]];
    end
    for (genvar v = 0; v < W; v++) begin : g_v
      if (v != w) begin : g_o
        (* ram_style = "distributed" *) logic [31:0] mem [0:31];
        initial for (int i = 0; i < 32; i++) mem[i] = '0;
        always_ff @(posedge clk) if (wl[w]) mem[wa[w]] <= nd[w];
        assign qo[w][v] = mem[wa[v]];
      end else begin : g_s assign qo[w][v] = '0; end
    end
  end
  always_comb for (int r = 0; r < 2*W; r++) begin
    rd[r] = '0;
    for (int w = 0; w < W; w++) rd[r] = rd[r] ^ q[w][r];
    if (r % 2 == 0) qb[r/2] = rd[r] & {32{enb[r/2]}};
    rd[r] = rd[r] & {32{en[r]}};
  end
  assign rdb = qb;
endmodule
