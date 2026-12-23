// 单周期运算单元，同时给出两个操作数的比较结果。每个发射口有两个：E1 的早期 ALU 和 E3 的晚期 ALU
// sh1add/sh2add/sh3add 只有 0 口的早期 ALU 能做（SHADD = 1）：它在加法器前面多一级，而加法是最长的路径之一。
// 这几条在别的口就等到下一拍变成 0 口，操作数没准备好也在 IS 等（不晚算）。SHIFT = 0 时没有移位。
// slt、sltu 也不晚算：比较器出来再绕回操作数是 E3 最长的路，而它们很少要晚算。
// 单比特指令（bset 等）很少用，放在乘法单元里。
// 合并结果的顺序按"谁最晚到"排：逻辑、返回地址等先合成一路，移位器和加法器出来都只再过一级。
// 结果只送一路出去：前递网是全核连线最密的地方，来源每多一路，布线就拥塞一分。
module alu import rv_pkg::*; #(parameter bit LATE = 1'b0, parameter bit SHIFT = 1'b1, parameter bit SHADD = 1'b0) (
  input  logic        en,                    // 0 = 不算，直接输出 pass（只有晚期的用）
  input  logic        is_sum, is_sh, is_slt, // 这条是加减法 / 移位 / 比较（已经和 en 相与，提前一拍算好）
  input  alu_t        op,
  input  logic [31:0] a, b,
  input  logic [31:0] link,                  // 返回地址（只有早期的用）
  input  logic [31:0] pass,                  // 只在 en = 0 时可以不是 0
  input  logic [4:0]  sa,                    // = b[4:0]
  input  logic        right,                 // = op.right。这两个只给移位器用，扇出大，外面单独放寄存器
  input  logic [4:0]  rr,                    // 循环右移几位（右移 = sa，左移 = -sa），外面提前算好
  output logic [31:0] y,
  output logic [31:0] s,                     // 加法器直接出来的，没有门控。只有访存基址用，比 y 少一级
  output logic        eq, lt
);
  logic [31:0] ash;
  (* keep = "true" *) logic [31:0] sum, x, m, mf, lo; // 固定最后一级只合并这几路。x：循环移位的结果；m：这一位取它；lo：其他所有结果
                                                      // mf：算术右移移空的位，要填符号位
  always_comb begin
    ash = a;
    if (SHADD) case (op.sh)
      2'd0: ash = a; 2'd1: ash = {a[30:0], 1'b0}; 2'd2: ash = {a[29:0], 2'b0}; default: ash = {a[28:0], 3'b0};
    endcase
  end
  assign sum = ash + (b ^ {32{op.sub}}) + 32'(op.sub);
  assign s   = sum;
  assign eq = a == b;
  assign lt = {a[31] ^ ~op.uns, a[30:0]} < {b[31] ^ ~op.uns, b[30:0]};     // 有符号比较 = 符号位取反以后的无符号比较
  // 每位正好一个 LUT（5 输入）。第 0 位的加法结果不经过进位链，到得早，先并进 lo，腾出位置给 slt / sltu
  assign y  = (m & x) | lo | {{31{is_sum}} & sum[31:1], !LATE & is_slt & lt};

  // 除了加法和移位以外的，分两路，都不是这一类时为 0：lg = 逻辑运算；ot = 返回地址、符号扩展。
  // 是哪一种先译成独热（只和指令有关，来得早），这样操作数到 lg、ot 都只有一级
  (* keep = "true" *) logic        is_lg, is_ln, is_xb, is_xh, is_lo;    // 逻辑；返回地址；sext.b；sext.h；低 16 位照搬（sext.h、zext.h）
  (* keep = "true" *) logic [31:0] lg, ot;
  logic [31:0] lb;
  logic        cal;
  assign cal   = en || !LATE;
  assign is_lg = cal && op.rsel == R_LOGIC;
  assign lb    = b ^ {32{op.invb}};
  assign lg    = {32{is_lg}} & (op.lop == 2'd0 ? a ^ lb : op.lop == 2'd1 ? a | lb : a & lb);
  assign is_ln = !LATE && op.rsel == R_LINK;
  assign is_xb = cal && op.rsel == R_MISC && op.misc == 2'd1;
  assign is_xh = cal && op.rsel == R_MISC && op.misc == 2'd2;
  assign is_lo = cal && op.rsel == R_MISC && op.misc[1];
  assign ot    = ({32{is_ln}} & link) | ({32{is_xb}} & {{24{a[7]}}, a[7:0]}) | ({32{is_xh}} & {{16{a[15]}}, 16'd0}) | ({32{is_lo}} & {16'd0, a[15:0]});
  assign lo = lg | ot | (mf & {32{a[31]}}) | (LATE ? pass : '0) | {31'd0, is_sum & sum[0]};

  // 移位 = 循环右移 rr 位 + 把移空的位换成填充位。从 a 到 x 是两个 LUT 加一个 F7 选择器：
  // 走线比 LUT 慢得多，所以宁可第一级用 8 选 1（两个 LUT 和 F7 在同一个 slice 里），少走一段线
  if (SHIFT) begin : g_sh
    logic [31:0] x1;
    rot8 u_r (.a, .s(rr[2:0]), .y(x1));
    for (genvar i = 0; i < 32; i++) begin : g_b
      logic k;
      assign x[i] = x1[(i + 8 * 32'(rr[4:3])) % 32];
      assign k    = right ? 6'(i) + {1'b0, sa} < 6'd32 : 5'(i) >= sa;
      assign m[i]  = is_sh & k;
      assign mf[i] = is_sh & op.arith & !k;
    end
  end else begin : g_nosh
    assign x  = '0;
    assign m  = '0;
    assign mf = '0;
  end
endmodule

// 循环右移 0～7 位。每位两个 4 选 1 的 LUT，再用同一个 slice 里的 F7 选一个。保持层次，不和别处的逻辑合并
(* keep_hierarchy = "yes" *)
module rot8 (input logic [31:0] a, input logic [2:0] s, output logic [31:0] y);
  for (genvar i = 0; i < 32; i++) begin : g_b
    logic t0, t1;
    assign t0 = a[(i + 32'(s[1:0])) % 32];
    assign t1 = a[(i + 4 + 32'(s[1:0])) % 32];
`ifdef SYNTHESIS
    MUXF7 u (.I0(t0), .I1(t1), .S(s[2]), .O(y[i]));
`else
    assign y[i] = s[2] ? t1 : t0;
`endif
  end
endmodule
