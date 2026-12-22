// 片上 RAM：4 个 32 位 bank，按字交错。A 口取指（一次 4 条，每个 bank 各自给地址），B 口读写数据
module tcm import rv_pkg::*; #(parameter INIT = "") (
  input  logic                    clk,
  input  logic [3:0][RAM_AW-5:0]  im_addr,
  output logic [3:0][31:0]        im_rdata,
  input  logic                    dm_en,
  input  logic [3:0]              dm_we,
  input  logic [RAM_AW-3:0]       dm_addr,
  input  logic [31:0]             dm_wdata,
  output logic [31:0]             dm_rdata
);
  logic [3:0][31:0] qb;
  logic [1:0]       sel;
  always_ff @(posedge clk) if (dm_en) sel <= dm_addr[1:0];
  assign dm_rdata = qb[sel];
  for (genvar b = 0; b < 4; b++) begin : g_bank
    tcm_bank #(.AW(RAM_AW - 4), .INIT(INIT), .IDX(b)) u (
      .clk, .aa(im_addr[b]), .qa(im_rdata[b]),
      .enb(dm_en && dm_addr[1:0] == 2'(b)), .web(dm_we), .ab(dm_addr[RAM_AW-3:2]), .db(dm_wdata), .qb(qb[b]));
  end
endmodule

module tcm_bank #(parameter int AW = 14, parameter INIT = "", parameter int IDX = 0) (
  input  logic          clk,
  input  logic [AW-1:0] aa,
  output logic [31:0]   qa,
  input  logic          enb,
  input  logic [3:0]    web,
  input  logic [AW-1:0] ab,
  input  logic [31:0]   db,
  output logic [31:0]   qb
);
  (* ram_style = "block" *) logic [31:0] mem [0:(1<<AW)-1] /*verilator public*/;
  // 初始内容：INIT 是文件名前缀，4 个 bank 各一个 .hex
  if (INIT != "" && IDX == 0) begin : g_i0 initial $readmemh({INIT, "_b0.hex"}, mem); end
  if (INIT != "" && IDX == 1) begin : g_i1 initial $readmemh({INIT, "_b1.hex"}, mem); end
  if (INIT != "" && IDX == 2) begin : g_i2 initial $readmemh({INIT, "_b2.hex"}, mem); end
  if (INIT != "" && IDX == 3) begin : g_i3 initial $readmemh({INIT, "_b3.hex"}, mem); end
  always_ff @(posedge clk) qa <= mem[aa];
  always_ff @(posedge clk) if (enb) begin
    for (int i = 0; i < 4; i++) if (web[i]) mem[ab][8*i +: 8] <= db[8*i +: 8];
    qb <= mem[ab];
  end
endmodule
