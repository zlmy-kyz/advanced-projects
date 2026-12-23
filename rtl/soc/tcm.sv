// 片上 RAM：4 个 32 位 bank，按字交错。A 口取指（一次 4 条，每个 bank 各自给地址），B 口读写数据。
// 两个口每拍都读，没有读使能：load 的地址要做加法，很晚，再用它产生使能就更晚了。写使能由写的一方按自己的地址分好 bank
module tcm import rv_pkg::*; (
  input  logic                    clk,
  input  logic [3:0][RAM_AW-5:0]  im_addr,
  output logic [3:0][31:0]        im_rdata,
  input  logic [3:0][3:0]         dm_we,       // [bank][字节]
  input  logic [RAM_AW-3:0]       dm_addr,
  input  logic [31:0]             dm_wdata,
  output logic [3:0][31:0]        dm_q         // 每个 bank 读出来的字，由用的一方选（和选字节合成一级）
);
  for (genvar b = 0; b < 4; b++) begin : g_bank
    tcm_bank #(.AW(RAM_AW - 4), .IDX(b)) u (
      .clk, .aa(im_addr[b]), .qa(im_rdata[b]),
      .web(dm_we[b]), .ab(dm_addr[RAM_AW-3:2]), .db(dm_wdata), .qb(dm_q[b]));
  end
endmodule

module tcm_bank #(parameter int AW = 14, parameter int IDX = 0) (
  input  logic          clk,
  input  logic [AW-1:0] aa,
  output logic [31:0]   qa,
  input  logic [3:0]    web,
  input  logic [AW-1:0] ab,
  input  logic [31:0]   db,
  output logic [31:0]   qb
);
  (* ram_style = "block" *) logic [31:0] mem [0:(1<<AW)-1] /*verilator public*/;
  // 上电内容 = 串口下载程序。定义了 TCM_INIT 才读文件（FPGA 综合、板级仿真）
`ifdef TCM_INIT
  if (IDX == 0) begin : g_i0 initial $readmemh("boot_b0.mem", mem); end
  if (IDX == 1) begin : g_i1 initial $readmemh("boot_b1.mem", mem); end
  if (IDX == 2) begin : g_i2 initial $readmemh("boot_b2.mem", mem); end
  if (IDX == 3) begin : g_i3 initial $readmemh("boot_b3.mem", mem); end
`endif
  always_ff @(posedge clk) qa <= mem[aa];
  always_ff @(posedge clk) begin
    for (int i = 0; i < 4; i++) if (web[i]) mem[ab][8*i +: 8] <= db[8*i +: 8];
    qb <= mem[ab];
  end
endmodule
