// 把 load 的数据并进一个操作数：rest = early | （g0 ? x0 : 0）| x1 | （ld ? load 数据 : 0），带符号扩展。每个用 load 数据的地方放一份。
// RAM 数据最晚到，从这里只过一级（6 输入：early、数据和它的使能、符号位和它的使能、其余的）；写缓冲来的早一些，过两级。
// 使能每份各算各的，用 keep 固定下来，不然综合会把各份的门控合并成一串
// N：符号位的选择放几份。一份要带动 24 位，离得远；放 3 份时每份只管 8 位，可以各自靠近。0 = 不带符号扩展（lb、lh 不会用到这一份）
module ld_or import rv_pkg::*; #(parameter int N = 1) (
  input  logic        ld,
  input  logic [31:0] early,                 // 早到的
  input  logic        g0,
  input  logic [31:0] x0, x1,                // 更早到的
  input  ldbus_t      l,
  output logic [31:0] rest
);
  logic [3:0]  e;                    // RAM 来的：四个字节、两处符号位的使能
  logic        h, b;
  logic        fw, fnb, fh, fb;      // 写缓冲来的：高半字、第 1 字节、两处符号位的使能
  logic [31:0] fx;
  logic       fs;                                        // 符号位（写缓冲来的）
  logic [2:0] q;                                         // 符号位（RAM 来的），分别给 [31:24]、[23:16]、[15:8]
  for (genvar n = 0; n < 3; n++) begin : g_q
    if (N == 0)     begin : g_0 assign q[n] = 1'b0; end
    else if (n < N) begin : g_y pick4 u_q (.d(l.s4), .s(l.sn), .q(q[n])); end
    else            begin : g_n assign q[n] = q[0]; end
  end
  if (N == 0) begin : g_f0 assign fs = 1'b0; end
  else        begin : g_f1 pick2 u_f (.e0(l.fse), .d0(l.fsc), .e1(l.fsv), .d1(l.fss), .q(fs)); end
  assign e   = {4{ld}} & l.ed;
  assign h   = ld & l.eh;
  assign b   = ld & l.eb;
  assign fw  = ld & l.w;
  assign fnb = ld & l.nb;
  assign fh  = ld & l.sx;
  assign fb  = ld & l.sb;
  assign fx  = ({32{g0}} & x0) | x1 | {{16{fw}} & l.f[31:16], {8{fnb}} & l.f[15:8], {8{ld}} & l.f[7:0]} | {{16{fh & fs}}, {8{fb & fs}}, 8'd0};
  assign rest = early | fx | {{8{e[3]}} & l.d[31:24], {8{e[2]}} & l.d[23:16], {8{e[1]}} & l.d[15:8], {8{e[0]}} & l.d[7:0]}
              | {{8{h & q[2]}}, {8{h & q[1]}}, {8{b & q[0]}}, 8'd0};
endmodule

// 符号位的最后一级选择。每个 ld_or 里各有一份，保持层次；不然综合会把十几份合并回一份，扇出变成三百多
module pick4 (input logic [3:0] d, s, output logic q);
  assign q = |(d & s);
endmodule
module pick2 (input logic e0, d0, e1, d1, output logic q);     // e0 优先
  assign q = e0 ? d0 : e1 & d1;
endmodule

// RAM 读出来的字按地址低两位对齐：选哪个字节提前译成独热。放两份，发射那边和 E3 那边各用各的
module ram_sel (
  input  logic        clk,
  input  logic [31:0] q,
  input  logic [1:0]  bn,                      // 下一拍：从第几个字节开始
  output logic [31:0] d
);
  logic [3:0] h;
  always_ff @(posedge clk) h <= 4'd1 << bn;
  aosel #(.N(4), .WD(8)) u0 (.s(h), .d(q), .y(d[7:0]));
  aosel #(.N(2), .WD(8)) u1 (.s({h[3] | h[2], h[1] | h[0]}), .d({q[31:24], q[15:8]}), .y(d[15:8]));
  assign d[31:16] = q[31:16];
endmodule

// 访存基址的最后一级：ld ? load 的数据 : （其余的 | ALU 当拍的加法结果）。两个 LUT 加一个 F7，F7 直接进触发器。
// 所以要送几个寄存器就放几份；保持层次，不然综合会合并成一份，F7 带两个触发器就得绕到外面走线
module base_sel import rv_pkg::*; #(parameter int N = 32) (
  input  logic [1:0]          es,              // ALU 当拍的结果：0 = 不用，j + 1 = 第 j 口
  input  logic [W-1:0][N-1:0] r,
  input  logic [N-1:0]        rest,
  input  logic                ld,
  input  logic [N-1:0]        m, nf, f,        // RAM 来的数据、它的使能；写缓冲来的数据
  output logic [N-1:0]        y
);
  for (genvar n = 0; n < N; n++) begin : g_b
    logic a0, a1;
    always_comb begin
      a0 = rest[n];
      for (int j = 0; j < W; j++) if (es == 2'(j + 1)) a0 = rest[n] | r[j][n];
    end
    assign a1 = f[n] | (nf[n] & m[n]);
    mux2f u (.a0, .a1, .s(ld), .y(y[n]));
  end
endmodule

// 按发射条数 k（全核最晚的信号之一）4 选 1，每一路是最多 N 个信号相或（AND = 1：相与）。两个 LUT 加一个 F7，k 只过一级
module kor #(parameter int N = 2, parameter bit AND = 0) (input logic [1:0] k, input logic [3:0][N-1:0] d, output logic y);
  logic a0, a1;
  assign a0 = AND ? (k[0] ? &d[1] : &d[0]) : (k[0] ? |d[1] : |d[0]);
  assign a1 = AND ? (k[0] ? &d[3] : &d[2]) : (k[0] ? |d[3] : |d[2]);
  mux2f u (.a0, .a1, .s(k[1]), .y);
endmodule

// 一位 2 选 1。综合时用 slice 里现成的 F7 选择器，正好接在两个 LUT 后面，几乎不占延迟
module mux2f (input logic a0, a1, s, output logic y);
  assign y = s ? a1 : a0;
endmodule
