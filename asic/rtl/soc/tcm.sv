// 片上 RAM，64KB，单口 SRAM 拼成：按字交错的 4 个 bank，每个 bank 2**BKW 块（BKW = 3：512 × 32，BKW = 2：1024 × 32）。
// 取指一次读 4 个 bank（每个 bank 各自给地址），数据口一次只碰一个 bank 的一块。两边碰到同一块时数据口优先，
// im_cf = 1：这一拍的取指没有取到，前端原地再取一次。代码和数据不在同一块（4 个 bank 合起来 16KB 或 8KB）里就不会撞。
// 单口的面积只有双口的一半，而且更快。
`ifndef BKW
`define BKW 2
`endif
module tcm import rv_pkg::*; #(parameter int BKW = `BKW) (
  input  logic                    clk, clk_m,
  input  logic                    im_req,      // 这一拍要取指
  input  logic [3:0][RAM_AW-5:0]  im_addr,
  output logic [3:0][31:0]        im_rdata,
  output logic                    im_cf,       // 撞上了，没取到
  input  logic                    dm_re,       // 这一拍要读数据
  input  logic [3:0][3:0]         dm_we,       // [bank][字节]
  input  logic [RAM_AW-3:0]       dm_addr,     // 字地址
  input  logic [31:0]             dm_wdata,
  output logic [31:0]             dm_q         // 读出来的那个字
);
  logic [3:0]       cf, da;
  logic [3:0][31:0] qb;
  for (genvar b = 0; b < 4; b++) begin : g_bank
    assign da[b] = |dm_we[b] || (dm_re && dm_addr[1:0] == 2'(b));       // 数据口用这个 bank
    assign cf[b] = da[b] && im_addr[b][RAM_AW-5 -: BKW] == dm_addr[RAM_AW-3 -: BKW];
    tcm_bank #(.AW(RAM_AW - 4), .BKW(BKW)) u (
      .clk, .clk_m, .ia(im_req), .aa(im_addr[b]), .qa(im_rdata[b]),
      .da(da[b]), .web(dm_we[b]), .ab(dm_addr[RAM_AW-3:2]), .db(dm_wdata), .qb(qb[b]));
  end
  assign im_cf = im_req && |cf;
  assign dm_q  = qb[0] | qb[1] | qb[2] | qb[3];              // 没读的 bank 输出 0
endmodule

module tcm_bank #(parameter int AW = 12, parameter int BKW = `BKW) (
  input  logic          clk, clk_m,
  input  logic          ia,                    // 取指
  input  logic [AW-1:0] aa,
  output logic [31:0]   qa,
  input  logic          da,                    // 数据口（读或写）
  input  logic [3:0]    web,
  input  logic [AW-1:0] ab,
  input  logic [31:0]   db,
  output logic [31:0]   qb                     // 上一拍没读就是 0
);
`ifdef SYNTHESIS
  localparam int NB = 1 << BKW, LW = AW - BKW;
  logic [NB-1:0]       is, ds;
  logic [NB-1:0][31:0] q;
  logic [NB-1:0]       ka, kb;                 // 上一拍读的是哪一块（独热）。4 选 1 的单元要 0.7 ns，与或只要一小半
  always_ff @(posedge clk) begin ka <= is; kb <= ds; end
  for (genvar d = 0; d < NB; d++) begin : g_d
    assign ds[d] = da && ab[AW-1 -: BKW] == BKW'(d);
    assign is[d] = ia && aa[AW-1 -: BKW] == BKW'(d);
    sram_1p #(.AW(LW), .DW(32)) u (.clk(clk_m), .en(ds[d] || is[d]), .we(ds[d] && |web), .a(ds[d] ? ab[LW-1:0] : aa[LW-1:0]), .d(db), .bm({{8{web[3]}}, {8{web[2]}}, {8{web[1]}}, {8{web[0]}}}), .q(q[d]));
  end
  aosel #(.N(NB), .WD(32)) u_a (.s(ka), .d(q), .y(qa));
  aosel #(.N(NB), .WD(32)) u_b (.s(kb), .d(q), .y(qb));
`else
  // 仿真：没读的、撞上的，一律给出乱码，谁用了就会出错
  logic [31:0] mem [0:(1<<AW)-1] /*verilator public*/;
  logic        hit;
  assign hit = da && ab[AW-1 -: BKW] == aa[AW-1 -: BKW];
  always_ff @(posedge clk) begin
    qa <= ia && !hit ? mem[aa] : 32'hBAD0_BAD1;
    qb <= !da ? 32'd0 : web == 0 ? mem[ab] : 32'hBAD0_BAD2;
    for (int i = 0; i < 4; i++) if (da && web[i]) mem[ab][8*i +: 8] <= db[8*i +: 8];
  end
`endif
endmodule
